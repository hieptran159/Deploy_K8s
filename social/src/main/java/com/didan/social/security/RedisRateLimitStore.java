package com.didan.social.security;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.stereotype.Component;

import java.util.concurrent.TimeUnit;

/**
 * Đếm rate-limit trên Redis (INCR + EXPIRE) — dùng chung khi backend chạy nhiều instance.
 * Bật bằng {@code app.ratelimit.backend=redis} (+ SPRING_DATA_REDIS_HOST).
 * Lỗi Redis lúc chạy -> fail-open (cho request qua) để không tự gây gián đoạn dịch vụ.
 */
@Component
@ConditionalOnProperty(name = "app.ratelimit.backend", havingValue = "redis")
public class RedisRateLimitStore implements RateLimitStore {

    private static final Logger logger = LoggerFactory.getLogger(RedisRateLimitStore.class);
    private static final String PREFIX = "rl:";

    private final StringRedisTemplate redis;

    public RedisRateLimitStore(StringRedisTemplate redis) {
        this.redis = redis;
    }

    @Override
    public long checkAndIncrement(String key, int limit, int windowSeconds) {
        String k = PREFIX + key;
        try {
            Long c = redis.opsForValue().increment(k);
            if (c == null) return -1;
            if (c == 1L) {
                redis.expire(k, windowSeconds, TimeUnit.SECONDS);
            }
            if (c > limit) {
                Long ttl = redis.getExpire(k, TimeUnit.SECONDS);
                return (ttl != null && ttl > 0) ? ttl : windowSeconds;
            }
            return -1;
        } catch (Exception e) {
            logger.warn("Redis rate-limit lỗi ({}) -> cho request qua (fail-open)", e.toString());
            return -1;
        }
    }
}
