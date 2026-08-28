package com.didan.social.security;

/**
 * Bộ đếm cửa sổ cố định cho {@link RateLimitFilter}. Có 2 hiện thực:
 *  - {@link InMemoryRateLimitStore}: đếm trong RAM, đúng khi backend chạy 1 instance (mặc định).
 *  - {@link RedisRateLimitStore}: đếm trên Redis, dùng chung khi backend chạy nhiều instance.
 * Chọn bằng property {@code app.ratelimit.backend} = {@code memory} | {@code redis}.
 */
public interface RateLimitStore {

    /**
     * Tăng bộ đếm cho {@code key} trong cửa sổ {@code windowSeconds} rồi kiểm tra ngưỡng.
     *
     * @return số giây phải chờ (Retry-After) nếu ĐÃ vượt {@code limit}; hoặc {@code -1} nếu còn cho qua.
     */
    long checkAndIncrement(String key, int limit, int windowSeconds);
}
