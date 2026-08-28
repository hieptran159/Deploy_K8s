package com.didan.social.security;

import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Component;

import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Đếm rate-limit trong bộ nhớ tiến trình. Đúng khi backend chạy 1 instance.
 * (Trước đây logic này nằm thẳng trong {@link RateLimitFilter}.)
 */
@Component
@ConditionalOnProperty(name = "app.ratelimit.backend", havingValue = "memory", matchIfMissing = true)
public class InMemoryRateLimitStore implements RateLimitStore {

    private final ConcurrentHashMap<String, Window> buckets = new ConcurrentHashMap<>();
    private final AtomicInteger sinceSweep = new AtomicInteger();

    @Override
    public long checkAndIncrement(String key, int limit, int windowSeconds) {
        long windowMs = windowSeconds * 1000L;
        long now = System.currentTimeMillis();

        Window w = buckets.computeIfAbsent(key, k -> new Window(now, windowMs));
        long retryAfterMs;
        synchronized (w) {
            if (now - w.start >= w.windowMs) {
                w.start = now;
                w.count.set(0);
            }
            long c = w.count.incrementAndGet();
            retryAfterMs = (c > limit) ? w.windowMs - (now - w.start) : -1;
        }

        maybeSweep(now);
        return retryAfterMs < 0 ? -1 : Math.max(1, (retryAfterMs + 999) / 1000);
    }

    private void maybeSweep(long now) {
        if (sinceSweep.incrementAndGet() < 500) return;
        sinceSweep.set(0);
        buckets.entrySet().removeIf(e -> now - e.getValue().start > e.getValue().windowMs);
    }

    private static final class Window {
        volatile long start;
        final long windowMs;
        final AtomicLong count = new AtomicLong();
        Window(long start, long windowMs) { this.start = start; this.windowMs = windowMs; }
    }
}
