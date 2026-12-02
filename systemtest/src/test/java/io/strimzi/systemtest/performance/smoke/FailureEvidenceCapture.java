/*
 * Copyright Strimzi authors.
 * License: Apache License 2.0 (see the file LICENSE or http://apache.org/licenses/LICENSE-2.0.html).
 */
package io.strimzi.systemtest.performance.smoke;

import org.apache.logging.log4j.LogManager;
import org.apache.logging.log4j.Logger;
import org.junit.jupiter.api.extension.ExtensionContext;
import org.junit.jupiter.api.extension.LifecycleMethodExecutionExceptionHandler;
import org.junit.jupiter.api.extension.TestExecutionExceptionHandler;

import java.io.File;
import java.util.concurrent.TimeUnit;

/**
 * TEMPORARY smoke-test helper (never part of the upstream PR). When a test or the class setup fails, it runs a read-only capture script
 * while the Kubernetes resources still exist (before the framework removes them) and then ALWAYS rethrows the original failure: a problem
 * in the capture can neither hide the failure nor turn it into a success. Cleanup is not changed in any way.
 */
public class FailureEvidenceCapture implements TestExecutionExceptionHandler, LifecycleMethodExecutionExceptionHandler {
    private static final Logger LOGGER = LogManager.getLogger(FailureEvidenceCapture.class);
    private static final long TIMEOUT_SECONDS = 240;

    @Override
    public void handleTestExecutionException(ExtensionContext context, Throwable failure) throws Throwable {
        capture(context.getRequiredTestMethod().getName(), System.getenv("STAGE3_CAPTURE_SCRIPT"), System.getenv("STAGE3_FAILURE_DIR"), TIMEOUT_SECONDS);
        throw failure;
    }

    @Override
    public void handleBeforeAllMethodExecutionException(ExtensionContext context, Throwable failure) throws Throwable {
        capture("beforeAll", System.getenv("STAGE3_CAPTURE_SCRIPT"), System.getenv("STAGE3_FAILURE_DIR"), TIMEOUT_SECONDS);
        throw failure;
    }

    @Override
    public void handleBeforeEachMethodExecutionException(ExtensionContext context, Throwable failure) throws Throwable {
        capture("beforeEach-" + context.getRequiredTestMethod().getName(), System.getenv("STAGE3_CAPTURE_SCRIPT"), System.getenv("STAGE3_FAILURE_DIR"), TIMEOUT_SECONDS);
        throw failure;
    }

    /**
     * Runs the capture script with a hard time limit. Never throws.
     *
     * @param name              Name of the failed phase, used as the sub-directory
     * @param script            Path of the capture script, or null if none is configured
     * @param directory         Output directory, or null if none is configured
     * @param timeoutSeconds    Hard limit after which the script is killed
     *
     * @return  True only if the script ran and exited with 0
     */
    public static boolean capture(String name, String script, String directory, long timeoutSeconds) {
        if (script == null || directory == null) {
            LOGGER.warn("Failure evidence capture is not configured, nothing captured for {}", name);
            return false;
        }
        try {
            final File output = new File(directory, name);
            if (!output.isDirectory() && !output.mkdirs()) {
                LOGGER.warn("Cannot create {}", output);
                return false;
            }
            final Process process = new ProcessBuilder("bash", script, output.getAbsolutePath())
                .redirectErrorStream(true)
                .redirectOutput(new File(output, "capture.log"))
                .start();
            if (!process.waitFor(timeoutSeconds, TimeUnit.SECONDS)) {
                process.destroyForcibly();
                LOGGER.warn("Failure evidence capture for {} timed out", name);
                return false;
            }
            return process.exitValue() == 0;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return false;
        } catch (Exception e) {
            LOGGER.warn("Failure evidence capture for {} failed", name, e);
            return false;
        }
    }
}
