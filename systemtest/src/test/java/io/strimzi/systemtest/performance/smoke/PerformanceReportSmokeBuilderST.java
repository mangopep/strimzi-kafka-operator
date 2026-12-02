/*
 * Copyright Strimzi authors.
 * License: Apache License 2.0 (see the file LICENSE or http://apache.org/licenses/LICENSE-2.0.html).
 */
package io.strimzi.systemtest.performance.smoke;

import io.strimzi.systemtest.performance.utils.UserOperatorPerformanceUtils.LatencyMetrics;

import java.io.IOException;
import java.util.List;
import java.util.Map;

/**
 * TEMPORARY CANDIDATE variant of the smoke test. It builds the report attributes through the new
 * {@code UserOperatorDataBuilder} and {@code TopicOperatorDataBuilder} using the same call chains as the migrated official
 * call sites. These are copies of those chains: the official test methods themselves are NOT executed by this class.
 * It only compiles with the nine PR files applied.
 */
public class PerformanceReportSmokeBuilderST extends PerformanceReportSmokeBase {

    @Override
    protected void reportUserOperatorCapacity(int successfulCreations, Map<Long, Map<String, List<Double>>> metricsHistory) throws IOException {
        userOperatorPerformanceReporter.builder()
            .withOperationTimeoutMs(UO_OPERATION_TIMEOUT_MS)
            .withWorkQueueSize(UO_CAPACITY_WORK_QUEUE_SIZE)
            .withControllerThreadPoolSize(UO_CONTROLLER_THREAD_POOL_SIZE)
            .withCacheRefreshIntervalMs(UO_CACHE_REFRESH_INTERVAL_MS)
            .withBatchQueueSize(UO_BATCH_QUEUE_SIZE)
            .withBatchMaximumBlockSize(UO_BATCH_MAXIMUM_BLOCK_SIZE)
            .withBatchMaximumBlockTimeMs(UO_BATCH_MAXIMUM_BLOCK_TIME_MS)
            // the official call site passes the controller thread pool size here, preserving the original report contents
            .withUserOperationsThreadPoolSize(UO_CONTROLLER_THREAD_POOL_SIZE)
            .withSuccessfulKafkaUsersCreated(successfulCreations)
            .withMetricsHistory(metricsHistory)
            .logCapacity(suiteTestStorage);
    }

    @Override
    protected void reportUserOperatorScalability(int numberOfKafkaUsers, long reconciliationTimeMs) throws IOException {
        userOperatorPerformanceReporter.builder()
            .withWorkQueueSize(UO_SCALABILITY_WORK_QUEUE_SIZE)
            .withBatchMaximumBlockSize(UO_BATCH_SIZE)
            .withNumberOfKafkaUsers(numberOfKafkaUsers)
            .withBatchMaximumBlockTimeMs(UO_BATCH_LINGER_MS)
            .withReconciliationIntervalMs(reconciliationTimeMs)
            .logScalability(suiteTestStorage);
    }

    @Override
    protected void reportUserOperatorLatency(int numberOfExistingUsers, LatencyMetrics latencyMetrics, Map<Long, Map<String, List<Double>>> metricsHistory) throws IOException {
        userOperatorPerformanceReporter.builder()
            .withWorkQueueSize(UO_LATENCY_WORK_QUEUE_SIZE)
            .withBatchMaximumBlockSize(UO_BATCH_SIZE)
            .withNumberOfKafkaUsers(numberOfExistingUsers)
            .withBatchMaximumBlockTimeMs(UO_BATCH_LINGER_MS)
            .withLatencyMetrics(latencyMetrics)
            .withMetricsHistory(metricsHistory)
            .logLatency(suiteTestStorage);
    }

    @Override
    protected void reportTopicOperatorCapacity(int successfulCreations, Map<Long, Map<String, List<Double>>> metricsHistory) throws IOException {
        topicOperatorPerformanceReporter.builder()
            .withMaxQueueSize(TO_CAPACITY_MAX_QUEUE_SIZE)
            .withMaxBatchSize(TO_CAPACITY_MAX_BATCH_SIZE)
            .withMaxBatchLingerMs(TO_CAPACITY_MAX_BATCH_LINGER_MS)
            .withSuccessfulKafkaTopicsCreated(successfulCreations)
            .withMetricsHistory(metricsHistory)
            .logCapacity(suiteTestStorage);
    }

    @Override
    protected void reportTopicOperatorScalability(int numberOfTopics, int numberOfEvents, long reconciliationTimeMs) throws IOException {
        topicOperatorPerformanceReporter.builder()
            .withMaxQueueSize(TO_SCALABILITY_MAX_QUEUE_SIZE)
            .withMaxBatchSize(TO_SCALABILITY_MAX_BATCH_SIZE)
            .withNumberOfTopics(numberOfTopics)
            .withNumberOfEvents(numberOfEvents)
            .withMaxBatchLingerMs(TO_SCALABILITY_MAX_BATCH_LINGER_MS)
            .withProcessType(TO_PROCESS_TYPE)
            .withReconciliationIntervalMs(reconciliationTimeMs)
            .logScalability(suiteTestStorage);
    }
}
