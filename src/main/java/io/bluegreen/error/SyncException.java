package io.bluegreen.error;

import io.bluegreen.domain.Engine;
import org.springframework.http.HttpStatus;

public class SyncException extends RuntimeException {

    private final HttpStatus status;
    private final String engine;

    public SyncException(String message, HttpStatus status) {
        this(message, status, null, null);
    }

    public SyncException(String message, HttpStatus status, String engine, Throwable cause) {
        super(message, cause);
        this.status = status;
        this.engine = engine;
    }

    public HttpStatus status() {
        return status;
    }

    public String engine() {
        return engine;
    }

    public static SyncException database(Engine engine, String action, Exception cause) {
        return new SyncException(
                "%s %s失败：%s".formatted(engine.displayName(), action, rootMessage(cause)),
                HttpStatus.SERVICE_UNAVAILABLE,
                engine.name(),
                cause);
    }

    public static SyncException gate(String message) {
        return new SyncException(message, HttpStatus.CONFLICT);
    }

    public static SyncException conflict(String message) {
        return new SyncException(message, HttpStatus.CONFLICT);
    }

    public static SyncException badRequest(String message) {
        return new SyncException(message, HttpStatus.BAD_REQUEST);
    }

    private static String rootMessage(Throwable throwable) {
        Throwable current = throwable;
        while (current.getCause() != null && current.getCause() != current) {
            current = current.getCause();
        }
        String message = current.getMessage();
        return message == null || message.isBlank() ? current.getClass().getSimpleName() : message;
    }
}
