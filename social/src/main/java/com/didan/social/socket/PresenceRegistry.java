package com.didan.social.socket;

import java.util.Collection;

/**
 * Theo dõi user nào đang online (heartbeat qua socket). Hai hiện thực:
 *  - {@link InMemoryPresenceRegistry}: map trong RAM, đúng khi socket chạy 1 instance (mặc định).
 *  - {@link RedisPresenceRegistry}: key có TTL trên Redis, dùng chung khi chạy nhiều instance.
 * Chọn theo {@code app.socket.store} (memory | redisson).
 */
public interface PresenceRegistry {

    /** Đánh dấu online (connect/heartbeat). @return true nếu VỪA chuyển offline->online. */
    boolean markOnline(String userId);

    /** Đánh dấu offline (bye/disconnect). @return true nếu trước đó đang online. */
    boolean markOffline(String userId);

    boolean isOnline(String userId);

    /**
     * Trả về (và loại bỏ) các user quá hạn heartbeat để caller báo bạn bè.
     * Bản Redis trả rỗng vì TTL tự dọn.
     */
    Collection<String> reapExpired();
}
