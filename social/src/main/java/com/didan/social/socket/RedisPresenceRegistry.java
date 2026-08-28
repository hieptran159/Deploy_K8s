package com.didan.social.socket;

import org.redisson.api.RBucket;
import org.redisson.api.RedissonClient;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Component;

import java.util.Collection;
import java.util.Collections;
import java.util.concurrent.TimeUnit;

/**
 * Presence dùng chung trên Redis (key "presence:&lt;userId&gt;" có TTL 45s).
 * Bật khi {@code app.socket.store=redisson}. Lỗi Redis -> coi như offline (degrade an toàn).
 * TTL tự dọn user mất kết nối nên {@link #reapExpired()} trả rỗng.
 */
@Component
@ConditionalOnProperty(name = "app.socket.store", havingValue = "redisson")
public class RedisPresenceRegistry implements PresenceRegistry {

    private static final Logger logger = LoggerFactory.getLogger(RedisPresenceRegistry.class);
    private static final long ONLINE_TTL_S = 45L;
    private static final String PREFIX = "presence:";

    private final RedissonClient redisson;

    public RedisPresenceRegistry(RedissonClient redisson) {
        this.redisson = redisson;
    }

    @Override
    public boolean isOnline(String userId) {
        try {
            return userId != null && redisson.getBucket(PREFIX + userId).isExists();
        } catch (Exception e) {
            logger.warn("presence isOnline lỗi: {}", e.toString());
            return false;
        }
    }

    @Override
    public boolean markOnline(String userId) {
        if (userId == null) return false;
        try {
            RBucket<String> b = redisson.getBucket(PREFIX + userId);
            boolean was = b.isExists();
            b.set("1", ONLINE_TTL_S, TimeUnit.SECONDS);
            return !was;
        } catch (Exception e) {
            logger.warn("presence markOnline lỗi: {}", e.toString());
            return false;
        }
    }

    @Override
    public boolean markOffline(String userId) {
        if (userId == null) return false;
        try {
            return redisson.getBucket(PREFIX + userId).delete();
        } catch (Exception e) {
            logger.warn("presence markOffline lỗi: {}", e.toString());
            return false;
        }
    }

    @Override
    public Collection<String> reapExpired() {
        return Collections.emptyList();
    }
}
