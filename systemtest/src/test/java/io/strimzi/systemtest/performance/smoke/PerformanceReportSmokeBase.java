/*
 * Copyright Strimzi authors.
 * License: Apache License 2.0 (see the file LICENSE or http://apache.org/licenses/LICENSE-2.0.html).
 */
package io.strimzi.systemtest.performance.smoke;

import io.fabric8.kubernetes.api.model.Container;
import io.fabric8.kubernetes.api.model.EnvVar;
import io.fabric8.kubernetes.api.model.Pod;
import io.fabric8.kubernetes.api.model.Quantity;
import io.fabric8.kubernetes.api.model.ResourceRequirements;
import io.fabric8.kubernetes.api.model.ResourceRequirementsBuilder;
import io.skodjob.kubetest4j.resources.KubeResourceManager;
import io.strimzi.api.kafka.model.common.template.ContainerEnvVar;
import io.strimzi.api.kafka.model.common.template.ContainerEnvVarBuilder;
import io.strimzi.api.kafka.model.common.template.ContainerTemplate;
import io.strimzi.api.kafka.model.kafka.Kafka;
import io.strimzi.api.kafka.model.kafka.KafkaResources;
import io.strimzi.api.kafka.model.kafka.entityoperator.EntityOperatorTemplate;
import io.strimzi.api.kafka.model.topic.KafkaTopic;
import io.strimzi.api.kafka.model.user.KafkaUser;
import io.strimzi.systemtest.AbstractST;
import io.strimzi.systemtest.Environment;
import io.strimzi.systemtest.TestConstants;
import io.strimzi.systemtest.annotations.IsolatedTest;
import io.strimzi.systemtest.enums.ConditionStatus;
import io.strimzi.systemtest.enums.CustomResourceStatus;
import io.strimzi.systemtest.enums.UserAuthType;
import io.strimzi.systemtest.metrics.TopicOperatorMetricsComponent;
import io.strimzi.systemtest.metrics.UserOperatorMetricsComponent;
import io.strimzi.systemtest.performance.gather.collectors.TopicOperatorMetricsCollector;
import io.strimzi.systemtest.performance.gather.collectors.UserOperatorMetricsCollector;
import io.strimzi.systemtest.performance.gather.schedulers.TopicOperatorMetricsCollectionScheduler;
import io.strimzi.systemtest.performance.gather.schedulers.UserOperatorMetricsCollectionScheduler;
import io.strimzi.systemtest.performance.report.TopicOperatorPerformanceReporter;
import io.strimzi.systemtest.performance.report.UserOperatorPerformanceReporter;
import io.strimzi.systemtest.performance.utils.UserOperatorPerformanceUtils;
import io.strimzi.systemtest.performance.utils.UserOperatorPerformanceUtils.LatencyMetrics;
import io.strimzi.systemtest.resources.CrdClients;
import io.strimzi.systemtest.resources.operator.SetupClusterOperator;
import io.strimzi.systemtest.storage.TestStorage;
import io.strimzi.systemtest.templates.crd.KafkaNodePoolTemplates;
import io.strimzi.systemtest.templates.crd.KafkaTemplates;
import io.strimzi.systemtest.templates.specific.ScraperTemplates;
import io.strimzi.systemtest.utils.kafkaUtils.KafkaTopicScalabilityUtils;
import io.strimzi.systemtest.utils.kafkaUtils.KafkaTopicUtils;
import io.strimzi.systemtest.utils.kafkaUtils.KafkaUtils;
import io.strimzi.systemtest.utils.kubeUtils.controllers.DeploymentUtils;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.MethodOrderer;
import org.junit.jupiter.api.Order;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.TestMethodOrder;
import org.junit.jupiter.api.extension.ExtendWith;
import tools.jackson.dataformat.yaml.YAMLMapper;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

/**
 * TEMPORARY smoke test (never part of the upstream PR) that exercises the five performance reporting paths against a real
 * Kubernetes cluster, a real Strimzi Cluster Operator, real Kafka and the real User and Topic Operators.
 * <p>
 * IMPORTANT: this is NOT the official performance test suite. The official call sites in
 * {@code UserOperatorPerformance}, {@code UserOperatorScalabilityPerformance}, {@code TopicOperatorPerformance} and
 * {@code TopicOperatorScalabilityPerformance} are NOT executed here. This class performs a heavily reduced real workload with the
 * project's own helpers and then builds the report through the abstract {@code report…} methods, which the two concrete
 * subclasses implement either with the legacy attribute maps (baseline) or with the new builders (candidate).
 * <p>
 * Reductions compared with the official tests (all deliberate, none hidden):
 * <ul>
 *     <li>1 broker + 1 controller with ephemeral storage instead of 3 + 3 with persistent storage; each has an explicit 768Mi memory request and limit
 *     (the value the official Topic Operator scalability test uses), instead of the 512Mi/256Mi template defaults of the first run;</li>
 *     <li>capacity: two batches of five users or topics instead of "create until failure" (topics use replication factor 1);</li>
 *     <li>scalability: 10 users and 2 topics instead of the full size ladders; the Topic Operator workload is "create and wait for
 *     Ready" because the official helper requires replication factor 3;</li>
 *     <li>latency: 10 existing users and 5 modifications instead of 1000-2000 users and 100 modifications;</li>
 *     <li>one Kafka cluster serves all five phases, but before EACH phase the Entity Operator is reconfigured with exactly the operator
 *     environment of the corresponding official test, rolled, and the APPLIED environment and the live Kafka spec are read back from Kubernetes
 *     into a runtime snapshot. The operator resources of the official tests (768Mi/750m, 1Gi/2 CPU) are NOT applied;</li>
 *     <li>the official Topic Operator tests set the variable {@code MAX_BATCH_LINGER_MS}, which the operator does not read (it reads
 *     {@code STRIMZI_MAX_BATCH_LINGER_MS}). The smoke test sets the official variable verbatim AND the real one, so that the reported value is true.</li>
 * </ul>
 */
@Tag("stage3-smoke")
@ExtendWith(FailureEvidenceCapture.class)
@TestMethodOrder(MethodOrderer.OrderAnnotation.class)
public abstract class PerformanceReportSmokeBase extends AbstractST {

    // ---- inputs, identical to the official tests unless stated otherwise ----
    // User Operator capacity: the first (default) argument set of UserOperatorPerformance#provideConfigurationsForCapacity
    protected static final String UO_CONTROLLER_THREAD_POOL_SIZE = "50";
    protected static final String UO_CACHE_REFRESH_INTERVAL_MS = "15000";
    protected static final String UO_BATCH_QUEUE_SIZE = "1024";
    protected static final String UO_BATCH_MAXIMUM_BLOCK_SIZE = "100";
    protected static final String UO_BATCH_MAXIMUM_BLOCK_TIME_MS = "100";
    protected static final String UO_USER_OPERATIONS_THREAD_POOL_SIZE = "4";
    protected static final String UO_CAPACITY_WORK_QUEUE_SIZE = "10000";
    protected static final String UO_OPERATION_TIMEOUT_MS = "300000";
    // User Operator scalability and latency constants of the official tests
    protected static final int UO_SCALABILITY_WORK_QUEUE_SIZE = 1024;
    protected static final int UO_LATENCY_WORK_QUEUE_SIZE = 4096;
    protected static final int UO_BATCH_SIZE = 100;
    protected static final int UO_BATCH_LINGER_MS = 100;
    // Topic Operator capacity: the default argument set of TopicOperatorPerformance#provideConfigurationsForCapacity
    protected static final String TO_CAPACITY_MAX_BATCH_SIZE = "100";
    protected static final String TO_CAPACITY_MAX_BATCH_LINGER_MS = "100";
    protected static final String TO_CAPACITY_MAX_QUEUE_SIZE = String.valueOf(Integer.MAX_VALUE);
    // Topic Operator scalability constants of the official test
    protected static final int TO_SCALABILITY_MAX_BATCH_SIZE = 100;
    protected static final int TO_SCALABILITY_MAX_BATCH_LINGER_MS = 100;
    protected static final int TO_SCALABILITY_MAX_QUEUE_SIZE = Integer.MAX_VALUE;
    protected static final String TO_PROCESS_TYPE = "TOPIC-CONCURRENT";

    // memory of the broker and of the controller: the value the official Topic Operator scalability test applies to its node pools (no CPU requests)
    protected static final String KAFKA_NODE_MEMORY = "768Mi";

    // ---- reduced workload sizes (smoke only) ----
    protected static final int CAPACITY_BATCH_SIZE = 5;
    protected static final int CAPACITY_BATCHES = 2;
    protected static final int UO_SCALABILITY_USERS = 10;
    protected static final int UO_LATENCY_EXISTING_USERS = 10;
    protected static final int UO_LATENCY_MODIFICATIONS = 5;
    protected static final int TO_SCALABILITY_EVENTS = 10;
    protected static final int TO_EVENTS_PER_TASK = 4;

    // ---- the operator environment each official test applies to its cluster (the official variable names are kept verbatim) ----
    private static final Map<String, String> NO_ENV = Map.of();
    private static final Map<String, String> UO_CAPACITY_ENV = envOf(
        "STRIMZI_WORK_QUEUE_SIZE", UO_CAPACITY_WORK_QUEUE_SIZE, "STRIMZI_CONTROLLER_THREAD_POOL_SIZE", UO_CONTROLLER_THREAD_POOL_SIZE,
        "STRIMZI_CACHE_REFRESH_INTERVAL_MS", UO_CACHE_REFRESH_INTERVAL_MS, "STRIMZI_BATCH_QUEUE_SIZE", UO_BATCH_QUEUE_SIZE,
        "STRIMZI_BATCH_MAXIMUM_BLOCK_SIZE", UO_BATCH_MAXIMUM_BLOCK_SIZE, "STRIMZI_BATCH_MAXIMUM_BLOCK_TIME_MS", UO_BATCH_MAXIMUM_BLOCK_TIME_MS,
        "STRIMZI_USER_OPERATIONS_THREAD_POOL_SIZE", UO_USER_OPERATIONS_THREAD_POOL_SIZE);
    private static final Map<String, String> UO_SCALABILITY_ENV = envOf(
        "STRIMZI_WORK_QUEUE_SIZE", String.valueOf(UO_SCALABILITY_WORK_QUEUE_SIZE), "STRIMZI_BATCH_MAXIMUM_BLOCK_SIZE", String.valueOf(UO_BATCH_SIZE),
        "STRIMZI_BATCH_MAXIMUM_BLOCK_TIME_MS", String.valueOf(UO_BATCH_LINGER_MS));
    private static final Map<String, String> UO_LATENCY_ENV = envOf(
        "STRIMZI_WORK_QUEUE_SIZE", String.valueOf(UO_LATENCY_WORK_QUEUE_SIZE), "STRIMZI_BATCH_MAXIMUM_BLOCK_SIZE", String.valueOf(UO_BATCH_SIZE),
        "STRIMZI_BATCH_MAXIMUM_BLOCK_TIME_MS", String.valueOf(UO_BATCH_LINGER_MS));
    // the official variable MAX_BATCH_LINGER_MS is not read by the Topic Operator: STRIMZI_MAX_BATCH_LINGER_MS is added so that the reported value is true
    private static final Map<String, String> TO_CAPACITY_ENV = envOf(
        "STRIMZI_USE_FINALIZERS", "false", "STRIMZI_ENABLE_ADDITIONAL_METRICS", "true", "STRIMZI_MAX_QUEUE_SIZE", TO_CAPACITY_MAX_QUEUE_SIZE,
        "STRIMZI_MAX_BATCH_SIZE", TO_CAPACITY_MAX_BATCH_SIZE, "MAX_BATCH_LINGER_MS", TO_CAPACITY_MAX_BATCH_LINGER_MS,
        "STRIMZI_MAX_BATCH_LINGER_MS", TO_CAPACITY_MAX_BATCH_LINGER_MS);
    private static final Map<String, String> TO_SCALABILITY_ENV = envOf(
        "STRIMZI_MAX_QUEUE_SIZE", String.valueOf(TO_SCALABILITY_MAX_QUEUE_SIZE), "STRIMZI_MAX_BATCH_SIZE", String.valueOf(TO_SCALABILITY_MAX_BATCH_SIZE),
        "MAX_BATCH_LINGER_MS", String.valueOf(TO_SCALABILITY_MAX_BATCH_LINGER_MS), "STRIMZI_MAX_BATCH_LINGER_MS", String.valueOf(TO_SCALABILITY_MAX_BATCH_LINGER_MS));

    protected final UserOperatorPerformanceReporter userOperatorPerformanceReporter = new UserOperatorPerformanceReporter();
    protected final TopicOperatorPerformanceReporter topicOperatorPerformanceReporter = new TopicOperatorPerformanceReporter();

    protected TestStorage suiteTestStorage;
    private UserOperatorMetricsCollectionScheduler userOperatorMetricsGatherer;
    private TopicOperatorMetricsCollectionScheduler topicOperatorMetricsGatherer;

    /**
     * Reports the User Operator capacity path.
     *
     * @param successfulCreations   Number of successfully created KafkaUsers
     * @param metricsHistory        Real metrics collected from the User Operator during the phase
     *
     * @throws IOException  If writing the report fails
     */
    protected abstract void reportUserOperatorCapacity(int successfulCreations, Map<Long, Map<String, List<Double>>> metricsHistory) throws IOException;

    /**
     * Reports the User Operator scalability path.
     *
     * @param numberOfKafkaUsers        Number of KafkaUsers whose full lifecycle was processed
     * @param reconciliationTimeMs      Measured total time
     *
     * @throws IOException  If writing the report fails
     */
    protected abstract void reportUserOperatorScalability(int numberOfKafkaUsers, long reconciliationTimeMs) throws IOException;

    /**
     * Reports the User Operator latency path.
     *
     * @param numberOfExistingUsers     Number of KafkaUsers used to establish the load
     * @param latencyMetrics            Measured latency metrics
     * @param metricsHistory            Real metrics collected from the User Operator during the phase
     *
     * @throws IOException  If writing the report fails
     */
    protected abstract void reportUserOperatorLatency(int numberOfExistingUsers, LatencyMetrics latencyMetrics, Map<Long, Map<String, List<Double>>> metricsHistory) throws IOException;

    /**
     * Reports the Topic Operator capacity path.
     *
     * @param successfulCreations   Number of successfully created KafkaTopics
     * @param metricsHistory        Real metrics collected from the Topic Operator during the phase
     *
     * @throws IOException  If writing the report fails
     */
    protected abstract void reportTopicOperatorCapacity(int successfulCreations, Map<Long, Map<String, List<Double>>> metricsHistory) throws IOException;

    /**
     * Reports the Topic Operator scalability path.
     *
     * @param numberOfTopics            Number of KafkaTopics created
     * @param numberOfEvents            Number of events as computed by the official test
     * @param reconciliationTimeMs      Measured time until all topics were Ready
     *
     * @throws IOException  If writing the report fails
     */
    protected abstract void reportTopicOperatorScalability(int numberOfTopics, int numberOfEvents, long reconciliationTimeMs) throws IOException;

    @BeforeAll
    void setUp() {
        SetupClusterOperator
            .getInstance()
            .withDefaultConfiguration()
            .install();

        suiteTestStorage = new TestStorage(KubeResourceManager.get().getTestContext(), TestConstants.CO_NAMESPACE);

        KubeResourceManager.get().createResourceWithWait(
            KafkaNodePoolTemplates.brokerPool(suiteTestStorage.getNamespaceName(), suiteTestStorage.getBrokerPoolName(), suiteTestStorage.getClusterName(), 1)
                .editSpec()
                    .withResources(kafkaNodeResources())
                .endSpec()
                .build(),
            KafkaNodePoolTemplates.controllerPool(suiteTestStorage.getNamespaceName(), suiteTestStorage.getControllerPoolName(), suiteTestStorage.getClusterName(), 1)
                .editSpec()
                    .withResources(kafkaNodeResources())
                .endSpec()
                .build()
        );

        KubeResourceManager.get().createResourceWithWait(
            KafkaTemplates.kafkaMetricsConfigMap(suiteTestStorage.getNamespaceName(), suiteTestStorage.getClusterName()),
            KafkaTemplates.kafkaWithMetrics(suiteTestStorage.getNamespaceName(), suiteTestStorage.getClusterName(), 1)
                .editSpec()
                    .editKafka()
                        .withNewKafkaAuthorizationSimple()
                        .endKafkaAuthorizationSimple()
                    .endKafka()
                    .editEntityOperator()
                        .editUserOperator()
                            .withReconciliationIntervalMs(10_000L)
                        .endUserOperator()
                        .editTopicOperator()
                            .withReconciliationIntervalMs(10_000L)
                        .endTopicOperator()
                    .endEntityOperator()
                .endSpec()
                .build(),
            ScraperTemplates.scraperPod(suiteTestStorage.getNamespaceName(), suiteTestStorage.getScraperName()).build()
        );

        suiteTestStorage.addToTestStorage(TestConstants.SCRAPER_POD_KEY,
            KubeResourceManager.get().kubeClient().listPodsByPrefixInName(suiteTestStorage.getNamespaceName(), suiteTestStorage.getScraperName()).get(0).getMetadata().getName());

        final UserOperatorMetricsCollector userOperatorCollector = new UserOperatorMetricsCollector.Builder()
            .withScraperPodName(suiteTestStorage.getScraperPodName())
            .withNamespaceName(suiteTestStorage.getNamespaceName())
            .withComponent(UserOperatorMetricsComponent.create(suiteTestStorage.getNamespaceName(), suiteTestStorage.getClusterName()))
            .build();
        userOperatorMetricsGatherer = UserOperatorMetricsCollectionScheduler.getInstance(userOperatorCollector, "strimzi.io/cluster=" + suiteTestStorage.getClusterName());

        final TopicOperatorMetricsCollector topicOperatorCollector = new TopicOperatorMetricsCollector.Builder()
            .withScraperPodName(suiteTestStorage.getScraperPodName())
            .withNamespaceName(suiteTestStorage.getNamespaceName())
            .withComponent(TopicOperatorMetricsComponent.create(suiteTestStorage.getNamespaceName(), suiteTestStorage.getClusterName()))
            .build();
        topicOperatorMetricsGatherer = TopicOperatorMetricsCollectionScheduler.getInstance(topicOperatorCollector, "strimzi.io/cluster=" + suiteTestStorage.getClusterName());
    }

    @IsolatedTest
    @Order(1)
    void testUserOperatorCapacityReport() throws IOException {
        configureEntityOperator(UO_CAPACITY_ENV, NO_ENV);
        int successfulCreations = 0;
        int liveUsers = 0;
        userOperatorMetricsGatherer.startCollecting();

        try {
            for (int batch = 0; batch < CAPACITY_BATCHES; batch++) {
                final int start = successfulCreations;
                final int end = successfulCreations + CAPACITY_BATCH_SIZE;
                final List<KafkaUser> users = UserOperatorPerformanceUtils.getListOfKafkaUsers(suiteTestStorage, suiteTestStorage.getUsername(), start, end, UserAuthType.Tls);
                UserOperatorPerformanceUtils.createAllUsersInListWithWait(suiteTestStorage, users, suiteTestStorage.getUsername());
                successfulCreations += CAPACITY_BATCH_SIZE;
            }
            liveUsers = CrdClients.kafkaUserClient().inNamespace(suiteTestStorage.getNamespaceName()).list().getItems().size();
        } finally {
            UserOperatorPerformanceUtils.cleanupKafkaUsers(suiteTestStorage);
            userOperatorMetricsGatherer.stopCollecting();
        }

        snapshotRuntime("uo_capacity", Map.of("liveResourcesBeforeCleanup", String.valueOf(liveUsers), "expectedCreations", String.valueOf(CAPACITY_BATCHES * CAPACITY_BATCH_SIZE),
            "metricsSamples", String.valueOf(userOperatorMetricsGatherer.getMetricsStore().size())));
        reportUserOperatorCapacity(successfulCreations, userOperatorMetricsGatherer.getMetricsStore());
    }

    @IsolatedTest
    @Order(2)
    void testUserOperatorScalabilityReport() throws IOException {
        configureEntityOperator(UO_SCALABILITY_ENV, NO_ENV);
        long reconciliationTimeMs = 0;

        try {
            reconciliationTimeMs = UserOperatorPerformanceUtils.processAllUsersConcurrently(suiteTestStorage, UO_SCALABILITY_USERS, 0, 0);
        } finally {
            UserOperatorPerformanceUtils.cleanupKafkaUsers(suiteTestStorage);
        }

        snapshotRuntime("uo_scalability", Map.of("requestedUsers", String.valueOf(UO_SCALABILITY_USERS)));
        reportUserOperatorScalability(UO_SCALABILITY_USERS, reconciliationTimeMs);
    }

    @IsolatedTest
    @Order(3)
    void testUserOperatorLatencyReport() throws IOException {
        configureEntityOperator(UO_LATENCY_ENV, NO_ENV);
        LatencyMetrics latencyMetrics = null;
        userOperatorMetricsGatherer.startCollecting();

        try {
            latencyMetrics = UserOperatorPerformanceUtils.measureLatencyUnderLoad(suiteTestStorage, UO_LATENCY_EXISTING_USERS, UO_LATENCY_MODIFICATIONS);
        } finally {
            UserOperatorPerformanceUtils.cleanupKafkaUsers(suiteTestStorage);
            userOperatorMetricsGatherer.stopCollecting();
        }

        snapshotRuntime("uo_latency", Map.of("existingUsers", String.valueOf(UO_LATENCY_EXISTING_USERS), "modifications", String.valueOf(UO_LATENCY_MODIFICATIONS),
            "metricsSamples", String.valueOf(userOperatorMetricsGatherer.getMetricsStore().size())));
        reportUserOperatorLatency(UO_LATENCY_EXISTING_USERS, latencyMetrics, userOperatorMetricsGatherer.getMetricsStore());
    }

    @IsolatedTest
    @Order(4)
    void testTopicOperatorCapacityReport() throws IOException {
        configureEntityOperator(NO_ENV, TO_CAPACITY_ENV);
        int successfulCreations = 0;
        int liveTopics = 0;
        topicOperatorMetricsGatherer.startCollecting();

        try {
            for (int batch = 0; batch < CAPACITY_BATCHES; batch++) {
                final int start = successfulCreations;
                final int end = successfulCreations + CAPACITY_BATCH_SIZE;
                // one broker only, therefore replication factor 1 (the official test uses 12 partitions, replication factor 3, min ISR 2)
                KafkaTopicScalabilityUtils.createTopicsViaK8s(suiteTestStorage.getNamespaceName(), suiteTestStorage.getClusterName(),
                    suiteTestStorage.getTopicName(), start, end, 1, 1, 1);
                KafkaTopicScalabilityUtils.waitForTopicStatus(suiteTestStorage.getNamespaceName(), suiteTestStorage.getTopicName(),
                    start, end, CustomResourceStatus.Ready, ConditionStatus.True);
                successfulCreations += CAPACITY_BATCH_SIZE;
            }
            liveTopics = CrdClients.kafkaTopicClient().inNamespace(suiteTestStorage.getNamespaceName()).list().getItems().size();
        } finally {
            deleteAllKafkaTopics();
            topicOperatorMetricsGatherer.stopCollecting();
        }

        snapshotRuntime("to_capacity", Map.of("liveResourcesBeforeCleanup", String.valueOf(liveTopics), "expectedCreations", String.valueOf(CAPACITY_BATCHES * CAPACITY_BATCH_SIZE),
            "metricsSamples", String.valueOf(topicOperatorMetricsGatherer.getMetricsStore().size())));
        reportTopicOperatorCapacity(successfulCreations, topicOperatorMetricsGatherer.getMetricsStore());
    }

    @IsolatedTest
    @Order(5)
    void testTopicOperatorScalabilityReport() throws IOException {
        configureEntityOperator(NO_ENV, TO_SCALABILITY_ENV);
        final int numberOfTasks = TO_SCALABILITY_EVENTS / TO_EVENTS_PER_TASK;
        final int numSpareEvents = TO_SCALABILITY_EVENTS % TO_EVENTS_PER_TASK;
        long reconciliationTimeMs = 0;

        try {
            final long start = System.currentTimeMillis();
            KafkaTopicScalabilityUtils.createTopicsViaK8s(suiteTestStorage.getNamespaceName(), suiteTestStorage.getClusterName(),
                suiteTestStorage.getTopicName(), numberOfTasks, 1, 1, 1);
            KafkaTopicScalabilityUtils.waitForTopicStatus(suiteTestStorage.getNamespaceName(), suiteTestStorage.getTopicName(),
                numberOfTasks, CustomResourceStatus.Ready, ConditionStatus.True);
            reconciliationTimeMs = System.currentTimeMillis() - start;
        } finally {
            deleteAllKafkaTopics();
        }

        snapshotRuntime("to_scalability", Map.of("topicsRequested", String.valueOf(numberOfTasks), "eventsComputed", String.valueOf((numberOfTasks * 3) + numSpareEvents)));
        reportTopicOperatorScalability(numberOfTasks, (numberOfTasks * 3) + numSpareEvents, reconciliationTimeMs);
    }

    private static ResourceRequirements kafkaNodeResources() {
        return new ResourceRequirementsBuilder()
            .addToRequests("memory", new Quantity(KAFKA_NODE_MEMORY))
            .addToLimits("memory", new Quantity(KAFKA_NODE_MEMORY))
            .build();
    }

    private static Map<String, String> envOf(String... namesAndValues) {
        final Map<String, String> env = new LinkedHashMap<>();
        for (int i = 0; i < namesAndValues.length; i += 2) {
            env.put(namesAndValues[i], namesAndValues[i + 1]);
        }
        return env;
    }

    /**
     * Applies the given operator environment to the live Entity Operator, but only if it differs from what is configured. It then waits until the
     * Entity Operator Deployment has rolled, its Pod is Ready and Kafka is Ready again; any failure to get there is an exception, never a pass.
     * The other operator receives the given environment too (empty means defaults).
     */
    private void configureEntityOperator(Map<String, String> userOperatorEnv, Map<String, String> topicOperatorEnv) {
        final String namespaceName = suiteTestStorage.getNamespaceName();
        final String clusterName = suiteTestStorage.getClusterName();
        final String eoDeploymentName = KafkaResources.entityOperatorDeploymentName(clusterName);

        final Kafka current = CrdClients.kafkaClient().inNamespace(namespaceName).withName(clusterName).get();
        final EntityOperatorTemplate currentTemplate = current.getSpec().getEntityOperator().getTemplate();
        final boolean unchanged = currentTemplate != null
            && userOperatorEnv.equals(envOf(currentTemplate.getUserOperatorContainer()))
            && topicOperatorEnv.equals(envOf(currentTemplate.getTopicOperatorContainer()));

        if (!unchanged) {
            final Map<String, String> eoPods = DeploymentUtils.depSnapshot(namespaceName, eoDeploymentName);
            KafkaUtils.replace(namespaceName, clusterName, kafka -> {
                final EntityOperatorTemplate template = kafka.getSpec().getEntityOperator().getTemplate() == null ? new EntityOperatorTemplate() : kafka.getSpec().getEntityOperator().getTemplate();
                template.setUserOperatorContainer(withEnv(template.getUserOperatorContainer(), userOperatorEnv));
                template.setTopicOperatorContainer(withEnv(template.getTopicOperatorContainer(), topicOperatorEnv));
                kafka.getSpec().getEntityOperator().setTemplate(template);
            });
            DeploymentUtils.waitTillDepHasRolled(namespaceName, eoDeploymentName, eoPods);
        }

        if (!DeploymentUtils.waitForDeploymentAndPodsReady(namespaceName, eoDeploymentName, 1)) {
            throw new IllegalStateException("The Entity Operator did not become ready after the reconfiguration");
        }
        if (!KafkaUtils.waitForKafkaReady(namespaceName, clusterName)) {
            throw new IllegalStateException("Kafka did not become Ready after the reconfiguration");
        }
    }

    private static Map<String, String> envOf(ContainerTemplate container) {
        final Map<String, String> env = new LinkedHashMap<>();
        if (container != null && container.getEnv() != null) {
            container.getEnv().forEach(e -> env.put(e.getName(), e.getValue()));
        }
        return env;
    }

    private static ContainerTemplate withEnv(ContainerTemplate existing, Map<String, String> env) {
        final ContainerTemplate container = existing == null ? new ContainerTemplate() : existing;
        final List<ContainerEnvVar> vars = new ArrayList<>();
        env.forEach((name, value) -> vars.add(new ContainerEnvVarBuilder().withName(name).withValue(value).build()));
        container.setEnv(vars);
        return container;
    }

    private Pod runningEntityOperatorPod() {
        final String prefix = KafkaResources.entityOperatorDeploymentName(suiteTestStorage.getClusterName());
        final List<Pod> pods = KubeResourceManager.get().kubeClient().listPods(suiteTestStorage.getNamespaceName()).stream()
            .filter(pod -> pod.getMetadata().getName().startsWith(prefix) && pod.getMetadata().getDeletionTimestamp() == null)
            .toList();
        if (pods.size() != 1) {
            throw new IllegalStateException("Expected exactly one running Entity Operator Pod but found " + pods.size());
        }
        return pods.get(0);
    }

    /**
     * Renders what the RUNNING Entity Operator Pod actually has: its name, whether it is Ready, whether Kafka is Ready, the plain environment of
     * both operator containers (as read from the Pod, not from the Deployment template), their memory limits and the workload facts.
     * Values that come from Secrets or field references are never rendered. This is a pure function so that it can be tested offline.
     *
     * @param pod               The running Entity Operator Pod
     * @param kafkaReady        Whether the Kafka custom resource has the Ready condition
     * @param workloadFacts     Facts about the workload that was actually run
     *
     * @return  Content of the runtime snapshot in the properties format read by the verifier
     */
    public static String renderRuntimeProperties(Pod pod, boolean kafkaReady, Map<String, String> workloadFacts) {
        final StringBuilder properties = new StringBuilder();
        final boolean podReady = pod.getStatus() != null && "Running".equals(pod.getStatus().getPhase())
            && pod.getStatus().getContainerStatuses() != null && !pod.getStatus().getContainerStatuses().isEmpty()
            && pod.getStatus().getContainerStatuses().stream().allMatch(status -> Boolean.TRUE.equals(status.getReady()));
        properties.append("eo.pod=").append(pod.getMetadata().getName()).append('\n');
        properties.append("eo.podReady=").append(podReady).append('\n');
        properties.append("kafka.ready=").append(kafkaReady).append('\n');

        for (Container container : pod.getSpec().getContainers()) {
            final String prefix = switch (container.getName()) {
                case "user-operator" -> "uo";
                case "topic-operator" -> "to";
                default -> null;
            };
            if (prefix == null) {
                continue;
            }
            if (container.getEnv() != null) {
                for (EnvVar env : container.getEnv()) {
                    if (env.getValue() != null) {
                        properties.append(prefix).append(".env.").append(env.getName()).append('=').append(env.getValue().replace("\n", "\\n")).append('\n');
                    }
                }
            }
            if (container.getResources() != null && container.getResources().getLimits() != null) {
                container.getResources().getLimits().forEach((k, v) -> properties.append(prefix).append(".limits.").append(k).append('=').append(v).append('\n'));
            }
        }
        properties.append("workload.brokers=1\nworkload.controllers=1\nworkload.storage=ephemeral\n");
        new TreeMap<>(workloadFacts).forEach((k, v) -> properties.append("workload.").append(k).append('=').append(v).append('\n'));
        return properties.toString();
    }

    /**
     * Writes what is ACTUALLY running right now next to, not inside, the report directory: the properties rendered from the running
     * Entity Operator Pod and the live Kafka spec serialized exactly like the report writer does it.
     */
    private void snapshotRuntime(String name, Map<String, String> workloadFacts) throws IOException {
        final Pod pod = runningEntityOperatorPod();
        final Kafka kafka = CrdClients.kafkaClient().inNamespace(suiteTestStorage.getNamespaceName()).withName(suiteTestStorage.getClusterName()).get();
        final boolean kafkaReady = kafka.getStatus() != null && kafka.getStatus().getConditions() != null
            && kafka.getStatus().getConditions().stream().anyMatch(condition -> "Ready".equals(condition.getType()) && "True".equals(condition.getStatus()));

        final Path runtimeDirectory = Path.of(Environment.PERFORMANCE_DIR).toAbsolutePath().normalize().getParent().resolve("runtime");
        Files.createDirectories(runtimeDirectory);
        Files.writeString(runtimeDirectory.resolve(name + ".properties"), renderRuntimeProperties(pod, kafkaReady, workloadFacts));
        Files.writeString(runtimeDirectory.resolve(name + ".kafka-spec.yaml"), new YAMLMapper().writeValueAsString(kafka.getSpec()));
    }

    private void deleteAllKafkaTopics() {
        final List<KafkaTopic> kafkaTopics = CrdClients.kafkaTopicClient().inNamespace(suiteTestStorage.getNamespaceName()).list().getItems();
        KubeResourceManager.get().deleteResourceAsyncWait(kafkaTopics.toArray(new KafkaTopic[0]));
        KafkaTopicUtils.waitForTopicWithPrefixDeletion(suiteTestStorage.getNamespaceName(), suiteTestStorage.getTopicName());
    }
}
