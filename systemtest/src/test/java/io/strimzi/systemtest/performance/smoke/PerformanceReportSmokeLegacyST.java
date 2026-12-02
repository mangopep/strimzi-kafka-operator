/*
 * Copyright Strimzi authors.
 * License: Apache License 2.0 (see the file LICENSE or http://apache.org/licenses/LICENSE-2.0.html).
 */
package io.strimzi.systemtest.performance.smoke;

import io.strimzi.systemtest.Environment;
import io.strimzi.systemtest.performance.PerformanceConstants;
import io.strimzi.systemtest.performance.TimeHolder;
import io.strimzi.systemtest.performance.utils.UserOperatorPerformanceUtils.LatencyMetrics;

import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * TEMPORARY BASELINE variant of the smoke test. It builds the report attributes exactly like the code on upstream main did
 * before the builders were introduced (the maps below are copied from the original call sites) and writes them with the real,
 * unmodified {@code BasePerformanceReporter}. It must compile and run on upstream main WITHOUT the nine PR files.
 */
public class PerformanceReportSmokeLegacyST extends PerformanceReportSmokeBase {

    private static final String UO_REPORT_DIRECTORY = "user-operator";
    private static final String TO_REPORT_DIRECTORY = "topic-operator";

    @Override
    protected void reportUserOperatorCapacity(int successfulCreations, Map<Long, Map<String, List<Double>>> metricsHistory) throws IOException {
        final Map<String, Object> performanceAttributes = new LinkedHashMap<>();

        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_OPERATION_TIMEOUT_MS, UO_OPERATION_TIMEOUT_MS);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_WORK_QUEUE_SIZE, UO_CAPACITY_WORK_QUEUE_SIZE);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_CONTROLLER_THREAD_POOL_SIZE, UO_CONTROLLER_THREAD_POOL_SIZE);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_CACHE_REFRESH_INTERVAL_MS, UO_CACHE_REFRESH_INTERVAL_MS);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_BATCH_QUEUE_SIZE, UO_BATCH_QUEUE_SIZE);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_BATCH_MAXIMUM_BLOCK_SIZE, UO_BATCH_MAXIMUM_BLOCK_SIZE);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_BATCH_MAXIMUM_BLOCK_TIME_MS, UO_BATCH_MAXIMUM_BLOCK_TIME_MS);
        // the original code reports the controller thread pool size under this key (see the official UserOperatorPerformance)
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_USER_OPERATIONS_THREAD_POOL_SIZE, UO_CONTROLLER_THREAD_POOL_SIZE);

        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_OUT_SUCCESSFUL_KAFKA_USERS_CREATED, successfulCreations);

        performanceAttributes.put(PerformanceConstants.METRICS_HISTORY, metricsHistory);

        userOperatorPerformanceReporter.logPerformanceData(suiteTestStorage, performanceAttributes, UO_REPORT_DIRECTORY + "/" + PerformanceConstants.GENERAL_CAPACITY_USE_CASE, TimeHolder.getActualTime(), Environment.PERFORMANCE_DIR);
    }

    @Override
    protected void reportUserOperatorScalability(int numberOfKafkaUsers, long reconciliationTimeMs) throws IOException {
        final Map<String, Object> performanceAttributes = new LinkedHashMap<>();

        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_WORK_QUEUE_SIZE, UO_SCALABILITY_WORK_QUEUE_SIZE);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_BATCH_MAXIMUM_BLOCK_SIZE, UO_BATCH_SIZE);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_NUMBER_OF_KAFKA_USERS, numberOfKafkaUsers);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_BATCH_MAXIMUM_BLOCK_TIME_MS, UO_BATCH_LINGER_MS);

        performanceAttributes.put(PerformanceConstants.OPERATOR_OUT_RECONCILIATION_INTERVAL, reconciliationTimeMs);

        userOperatorPerformanceReporter.logPerformanceData(suiteTestStorage, performanceAttributes, UO_REPORT_DIRECTORY + "/" + PerformanceConstants.GENERAL_SCALABILITY_USE_CASE, TimeHolder.getActualTime(), Environment.PERFORMANCE_DIR);
    }

    @Override
    protected void reportUserOperatorLatency(int numberOfExistingUsers, LatencyMetrics latencyMetrics, Map<Long, Map<String, List<Double>>> metricsHistory) throws IOException {
        final Map<String, Object> performanceAttributes = new LinkedHashMap<>();

        // Input parameters
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_WORK_QUEUE_SIZE, UO_LATENCY_WORK_QUEUE_SIZE);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_BATCH_MAXIMUM_BLOCK_SIZE, UO_BATCH_SIZE);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_NUMBER_OF_KAFKA_USERS, numberOfExistingUsers);
        performanceAttributes.put(PerformanceConstants.USER_OPERATOR_IN_BATCH_MAXIMUM_BLOCK_TIME_MS, UO_BATCH_LINGER_MS);

        // Latency metrics
        performanceAttributes.put(PerformanceConstants.OPERATOR_OUT_MIN_LATENCY, latencyMetrics.min());
        performanceAttributes.put(PerformanceConstants.OPERATOR_OUT_MAX_LATENCY, latencyMetrics.max());
        performanceAttributes.put(PerformanceConstants.OPERATOR_OUT_AVERAGE_LATENCY, latencyMetrics.average());
        performanceAttributes.put(PerformanceConstants.OPERATOR_OUT_P50_LATENCY, latencyMetrics.p50());
        performanceAttributes.put(PerformanceConstants.OPERATOR_OUT_P95_LATENCY, latencyMetrics.p95());
        performanceAttributes.put(PerformanceConstants.OPERATOR_OUT_P99_LATENCY, latencyMetrics.p99());

        performanceAttributes.put(PerformanceConstants.METRICS_HISTORY, metricsHistory);

        userOperatorPerformanceReporter.logPerformanceData(suiteTestStorage, performanceAttributes, UO_REPORT_DIRECTORY + "/" + PerformanceConstants.GENERAL_LATENCY_USE_CASE, TimeHolder.getActualTime(), Environment.PERFORMANCE_DIR);
    }

    @Override
    protected void reportTopicOperatorCapacity(int successfulCreations, Map<Long, Map<String, List<Double>>> metricsHistory) throws IOException {
        final Map<String, Object> performanceAttributes = new LinkedHashMap<>();

        performanceAttributes.put(PerformanceConstants.TOPIC_OPERATOR_IN_MAX_QUEUE_SIZE, TO_CAPACITY_MAX_QUEUE_SIZE);
        performanceAttributes.put(PerformanceConstants.TOPIC_OPERATOR_IN_MAX_BATCH_SIZE, TO_CAPACITY_MAX_BATCH_SIZE);
        performanceAttributes.put(PerformanceConstants.TOPIC_OPERATOR_IN_MAX_BATCH_LINGER_MS, TO_CAPACITY_MAX_BATCH_LINGER_MS);

        performanceAttributes.put(PerformanceConstants.TOPIC_OPERATOR_OUT_SUCCESSFUL_KAFKA_TOPICS_CREATED, successfulCreations);

        performanceAttributes.put(PerformanceConstants.METRICS_HISTORY, metricsHistory);

        topicOperatorPerformanceReporter.logPerformanceData(suiteTestStorage, performanceAttributes, TO_REPORT_DIRECTORY + "/" + PerformanceConstants.GENERAL_CAPACITY_USE_CASE, TimeHolder.getActualTime(), Environment.PERFORMANCE_DIR);
    }

    @Override
    protected void reportTopicOperatorScalability(int numberOfTopics, int numberOfEvents, long reconciliationTimeMs) throws IOException {
        final Map<String, Object> performanceAttributes = new LinkedHashMap<>();

        performanceAttributes.put(PerformanceConstants.TOPIC_OPERATOR_IN_MAX_QUEUE_SIZE, TO_SCALABILITY_MAX_QUEUE_SIZE);
        performanceAttributes.put(PerformanceConstants.TOPIC_OPERATOR_IN_MAX_BATCH_SIZE, TO_SCALABILITY_MAX_BATCH_SIZE);
        performanceAttributes.put(PerformanceConstants.TOPIC_OPERATOR_IN_NUMBER_OF_TOPICS, numberOfTopics);
        performanceAttributes.put(PerformanceConstants.TOPIC_OPERATOR_IN_NUMBER_OF_EVENTS, numberOfEvents);
        performanceAttributes.put(PerformanceConstants.TOPIC_OPERATOR_IN_MAX_BATCH_LINGER_MS, TO_SCALABILITY_MAX_BATCH_LINGER_MS);
        performanceAttributes.put(PerformanceConstants.TOPIC_OPERATOR_IN_PROCESS_TYPE, TO_PROCESS_TYPE);

        performanceAttributes.put(PerformanceConstants.OPERATOR_OUT_RECONCILIATION_INTERVAL, reconciliationTimeMs);

        topicOperatorPerformanceReporter.logPerformanceData(suiteTestStorage, performanceAttributes, TO_REPORT_DIRECTORY + "/" + PerformanceConstants.GENERAL_SCALABILITY_USE_CASE, TimeHolder.getActualTime(), Environment.PERFORMANCE_DIR);
    }
}
