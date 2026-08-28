package com.didan.social.security;

import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.core.Ordered;
import org.springframework.stereotype.Component;
import org.springframework.util.StringUtils;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;

/**
 * Chặn dội request (brute-force mật khẩu, spam gửi OTP) ở các route công khai /auth/**.
 * Bộ đếm cửa sổ cố định, khóa theo IP client. Vượt ngưỡng -> HTTP 429 + header Retry-After,
 * body giữ đúng dạng ResponseData.
 *
 * Việc ĐẾM được uỷ cho {@link RateLimitStore}: mặc định {@link InMemoryRateLimitStore}
 * (1 instance); đặt {@code app.ratelimit.backend=redis} để đếm chung trên Redis khi backend
 * chạy nhiều instance.
 */
@Component
public class RateLimitFilter extends OncePerRequestFilter implements Ordered {

    private static final Logger logger = LoggerFactory.getLogger(RateLimitFilter.class);

    @Value("${app.ratelimit.enabled:true}")
    private boolean enabled;

    // limit / windowSeconds cho từng nhóm route
    @Value("${app.ratelimit.signin:20}")        private int signinLimit;
    @Value("${app.ratelimit.signin-window:300}") private int signinWindow;
    @Value("${app.ratelimit.signup:6}")          private int signupLimit;
    @Value("${app.ratelimit.signup-window:3600}") private int signupWindow;
    @Value("${app.ratelimit.otp-send:5}")        private int otpSendLimit;
    @Value("${app.ratelimit.otp-send-window:900}") private int otpSendWindow;
    @Value("${app.ratelimit.otp-check:20}")      private int otpCheckLimit;
    @Value("${app.ratelimit.otp-check-window:600}") private int otpCheckWindow;
    @Value("${app.ratelimit.default:40}")        private int defaultLimit;
    @Value("${app.ratelimit.default-window:300}") private int defaultWindow;
    // Chỉ tin X-Forwarded-For / X-Real-IP khi CHẮC CHẮN có reverse proxy tin cậy phía trước
    // (nginx / Cloudflare). Nếu backend lộ trực tiếp, để false -> dùng IP TCP thật (không giả được).
    @Value("${app.ratelimit.trust-forwarded:false}") private boolean trustForwarded;

    // Mặc định in-memory; Spring ghi đè bằng bean được chọn qua app.ratelimit.backend.
    private RateLimitStore store = new InMemoryRateLimitStore();

    @Autowired(required = false)
    public void setStore(RateLimitStore store) {
        if (store != null) this.store = store;
    }

    @Override
    public int getOrder() {
        return Ordered.HIGHEST_PRECEDENCE + 5; // trước JwtAuthenticationFilter và security chain
    }

    @Override
    protected boolean shouldNotFilter(HttpServletRequest request) {
        if (!enabled) return true;
        String m = request.getMethod();
        if (!"POST".equalsIgnoreCase(m) && !"PATCH".equalsIgnoreCase(m)) return true;
        String p = request.getRequestURI();
        return p == null || !p.startsWith("/auth/");
    }

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain)
            throws ServletException, IOException {
        String path = request.getRequestURI();
        String bucket;
        int limit, windowSec;
        if (path.startsWith("/auth/signin")) {
            bucket = "signin"; limit = signinLimit; windowSec = signinWindow;
        } else if (path.startsWith("/auth/signup")) {
            bucket = "signup"; limit = signupLimit; windowSec = signupWindow;
        } else if (path.startsWith("/auth/resend-verify") || path.startsWith("/auth/token-reset")) {
            bucket = "otp-send"; limit = otpSendLimit; windowSec = otpSendWindow;
        } else if (path.startsWith("/auth/verify") || path.startsWith("/auth/reset")
                || path.startsWith("/auth/2fa/verify")) {
            bucket = "otp-check"; limit = otpCheckLimit; windowSec = otpCheckWindow;
        } else {
            bucket = "default"; limit = defaultLimit; windowSec = defaultWindow;
        }

        String ip = clientIp(request);
        long retryAfterSec = store.checkAndIncrement(bucket + "|" + ip, limit, windowSec);

        if (retryAfterSec >= 0) {
            retryAfterSec = Math.max(1, retryAfterSec);
            logger.warn("Rate limit {} vượt ngưỡng ({}), IP {} - chặn {}s", bucket, limit, ip, retryAfterSec);
            response.setStatus(429);
            response.setHeader("Retry-After", String.valueOf(retryAfterSec));
            response.setContentType("application/json");
            response.setCharacterEncoding("UTF-8");
            response.getWriter().write(
                "{\"success\":false,\"statusCode\":429,\"description\":\"Bạn thao tác quá nhanh. Vui lòng thử lại sau "
                + retryAfterSec + " giây.\"}");
            return;
        }
        chain.doFilter(request, response);
    }

    private String clientIp(HttpServletRequest request) {
        if (trustForwarded) {
            // Header do proxy ghi đè (1 giá trị) -> đáng tin hơn X-Forwarded-For
            String cf = request.getHeader("CF-Connecting-IP");
            if (StringUtils.hasText(cf)) return cf.trim();
            String real = request.getHeader("X-Real-IP");
            if (StringUtils.hasText(real)) return real.trim();
            // X-Forwarded-For: lấy entry CUỐI (hop tin cậy gần nhất thêm vào),
            // tránh phần đầu do client tự bịa để giả IP.
            String xff = request.getHeader("X-Forwarded-For");
            if (StringUtils.hasText(xff)) {
                String[] parts = xff.split(",");
                return parts[parts.length - 1].trim();
            }
        }
        // Mặc định: IP TCP thật, không thể giả bằng header
        return request.getRemoteAddr();
    }
}
