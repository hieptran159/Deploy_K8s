-- =============================================================================
-- V1 — Baseline schema
-- =============================================================================
-- Ảnh chụp toàn bộ schema tại thời điểm bắt đầu dùng Flyway. Dựng lại từ các
-- @Entity trong com.didan.social.entity (+ lịch sử ddl-auto=update): 21 bảng.
--
--  * DB ĐANG CHẠY (đã có bảng do ddl-auto tạo): Flyway chỉ "baseline" — ghi 1 dòng
--    vào flyway_schema_history ở version 1 và KHÔNG chạy file này.
--  * DB TRỐNG (CI / máy mới, không nạp social/db.sql): file này dựng schema.
--
-- Quy ước:
--  - Cột id: VARCHAR(50), sinh ở tầng service (UUID/short-id) — không AUTO_INCREMENT.
--  - Cột cờ int (is_admin, *_public, deactivated, twofa_enabled...): NULL = mặc định.
--  - body/content/message: TEXT (nội dung dài; message có thể là chuỗi 'enc1:'+base64).
--  - Các unique-index trùng PK trong bản dump cũ (social/db.sql) đã lược bỏ.
--
-- Khi chuyển sang spring.jpa.hibernate.ddl-auto=validate, hãy sinh lại file này từ
-- một DB thật đã qua ddl-auto bằng scripts/flyway-baseline.sh (chính xác 100%).
-- =============================================================================

SET NAMES utf8mb4;
SET FOREIGN_KEY_CHECKS = 0;

-- ---- users ------------------------------------------------------------------
CREATE TABLE users (
  user_id                VARCHAR(50)  NOT NULL,
  is_admin               INT          NOT NULL DEFAULT 0,
  full_name              VARCHAR(255) NOT NULL,
  email                  VARCHAR(255) NOT NULL,
  password               VARCHAR(255) NOT NULL,
  profile_avatar         VARCHAR(255) NOT NULL DEFAULT '',
  date_of_birth          DATE         NOT NULL,
  reset_password_expires DATETIME     NULL,
  reset_password_token   VARCHAR(255) NULL,
  access_token           VARCHAR(255) NULL,
  refresh_token          VARCHAR(512) NULL,
  twofa_enabled          INT          NULL,
  twofa_code             VARCHAR(12)  NULL,
  twofa_expires          DATETIME     NULL,
  email_verified         INT          NULL,
  verify_code            VARCHAR(12)  NULL,
  cover_url              VARCHAR(255) NULL,
  deactivated            INT          NULL,
  nickname               VARCHAR(100) NULL,
  phone                  VARCHAR(30)  NULL,
  address                VARCHAR(255) NULL,
  hobbies                VARCHAR(500) NULL,
  slogan                 VARCHAR(255) NULL,
  nickname_public        INT          NULL,
  phone_public           INT          NULL,
  address_public         INT          NULL,
  hobbies_public         INT          NULL,
  slogan_public          INT          NULL,
  PRIMARY KEY (user_id),
  UNIQUE KEY uq_users_email (email)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- blacklist_token (token đăng xuất / đổi mật khẩu / bị khoá) -------------
CREATE TABLE blacklist_token (
  token VARCHAR(255) NOT NULL,
  PRIMARY KEY (token)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- blacklist_user (khoá tài khoản) --------------------------------------
CREATE TABLE blacklist_user (
  user_id           VARCHAR(50) NOT NULL,
  status            VARCHAR(50) NOT NULL DEFAULT 'pending',
  reported_quantity INT         NOT NULL DEFAULT 0,
  blocked_at        DATETIME    NULL,
  PRIMARY KEY (user_id),
  CONSTRAINT fk_blacklist_user_user FOREIGN KEY (user_id) REFERENCES users (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- posts ---------------------------------------------------------------
CREATE TABLE posts (
  post_id    VARCHAR(50)  NOT NULL,
  title      VARCHAR(255) NOT NULL,
  post_img   VARCHAR(255) NULL,
  body       TEXT         NOT NULL,
  posted_at  DATETIME     NOT NULL,
  edited_at  DATETIME     NULL,
  status     VARCHAR(20)  NULL,
  visibility VARCHAR(20)  NULL,
  PRIMARY KEY (post_id),
  KEY idx_posts_feed (posted_at DESC, post_id ASC)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- comments ----------------------------------------------------------
CREATE TABLE comments (
  comment_id  VARCHAR(50)  NOT NULL,
  content     TEXT         NOT NULL,
  comment_img VARCHAR(255) NULL,
  comment_at  DATETIME     NOT NULL,
  edited_at   DATETIME     NULL,
  parent_id   VARCHAR(36)  NULL,
  PRIMARY KEY (comment_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- conversations -----------------------------------------------------
CREATE TABLE conversations (
  conversation_id   VARCHAR(50)  NOT NULL,
  conversation_name VARCHAR(100) NOT NULL,
  avatar_url        VARCHAR(255) NULL,
  created_at        DATETIME     NOT NULL,
  PRIMARY KEY (conversation_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- messages --------------------------------------------------------
CREATE TABLE messages (
  message_id      VARCHAR(50)  NOT NULL,
  conversation_id VARCHAR(50)  NULL,
  sender_id       VARCHAR(50)  NULL,
  content         TEXT         NOT NULL,
  messageImg      VARCHAR(255) NULL,
  message_img     VARCHAR(255) NULL,   -- cột cũ trong bản dump gốc, giữ để khớp DB hiện có
  sent_at         DATETIME     NOT NULL,
  recalled        BIT(1)       NULL,
  PRIMARY KEY (message_id),
  KEY idx_msg_conv_sent (conversation_id, sent_at),
  KEY idx_messages_sender (sender_id),
  CONSTRAINT fk_messages_conversation FOREIGN KEY (conversation_id) REFERENCES conversations (conversation_id),
  CONSTRAINT fk_messages_sender       FOREIGN KEY (sender_id)       REFERENCES users (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- participants (thành viên hội thoại) --------------------------
CREATE TABLE participants (
  conversation_id VARCHAR(50) NOT NULL,
  user_id         VARCHAR(50) NOT NULL,
  muted           INT         NULL,
  PRIMARY KEY (conversation_id, user_id),
  KEY idx_participants_user (user_id),
  CONSTRAINT fk_participants_conversation FOREIGN KEY (conversation_id) REFERENCES conversations (conversation_id),
  CONSTRAINT fk_participants_user         FOREIGN KEY (user_id)         REFERENCES users (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- followers (kết bạn: status pending/accepted, NULL=bạn cũ) ----
CREATE TABLE followers (
  follower_id VARCHAR(50) NOT NULL,
  followed_id VARCHAR(50) NOT NULL,
  status      VARCHAR(20) NULL,
  PRIMARY KEY (follower_id, followed_id),
  KEY idx_followers_followed (followed_id),
  CONSTRAINT fk_followers_follower FOREIGN KEY (follower_id) REFERENCES users (user_id),
  CONSTRAINT fk_followers_followed FOREIGN KEY (followed_id) REFERENCES users (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- post_likes (type = LIKE|LOVE|HAHA|WOW|SAD|ANGRY, NULL=LIKE) --
CREATE TABLE post_likes (
  post_id VARCHAR(50) NOT NULL,
  user_id VARCHAR(50) NOT NULL,
  type    VARCHAR(20) NULL,
  PRIMARY KEY (post_id, user_id),
  KEY idx_post_likes_user (user_id),
  CONSTRAINT fk_post_likes_post FOREIGN KEY (post_id) REFERENCES posts (post_id),
  CONSTRAINT fk_post_likes_user FOREIGN KEY (user_id) REFERENCES users (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- comment_likes ----------------------------------------------
CREATE TABLE comment_likes (
  comment_id VARCHAR(50) NOT NULL,
  user_id    VARCHAR(50) NOT NULL,
  type       VARCHAR(20) NULL,
  PRIMARY KEY (comment_id, user_id),
  KEY idx_comment_likes_user (user_id),
  CONSTRAINT fk_comment_likes_comment FOREIGN KEY (comment_id) REFERENCES comments (comment_id),
  CONSTRAINT fk_comment_likes_user    FOREIGN KEY (user_id)    REFERENCES users (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- user_posts (bài thuộc về ai) -----------------------------
CREATE TABLE user_posts (
  post_id VARCHAR(50) NOT NULL,
  user_id VARCHAR(50) NOT NULL,
  PRIMARY KEY (post_id, user_id),
  KEY idx_user_posts_user (user_id),
  CONSTRAINT fk_user_posts_post FOREIGN KEY (post_id) REFERENCES posts (post_id),
  CONSTRAINT fk_user_posts_user FOREIGN KEY (user_id) REFERENCES users (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- user_comment (bình luận nào của ai trên bài nào) --------
CREATE TABLE user_comment (
  post_id    VARCHAR(50) NOT NULL,
  comment_id VARCHAR(50) NOT NULL,
  user_id    VARCHAR(50) NOT NULL,
  PRIMARY KEY (post_id, comment_id, user_id),
  UNIQUE KEY uq_user_comment_comment (comment_id),
  KEY idx_usercomment_comment (comment_id),
  KEY idx_usercomment_post (post_id),
  KEY idx_user_comment_user (user_id),
  CONSTRAINT fk_user_comment_post    FOREIGN KEY (post_id)    REFERENCES posts (post_id),
  CONSTRAINT fk_user_comment_comment FOREIGN KEY (comment_id) REFERENCES comments (comment_id),
  CONSTRAINT fk_user_comment_user    FOREIGN KEY (user_id)    REFERENCES users (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- blocks (A chặn B, một chiều; ddl-auto) ------------------
CREATE TABLE blocks (
  blocker_id VARCHAR(50) NOT NULL,
  blocked_id VARCHAR(50) NOT NULL,
  created_at DATETIME    NULL,
  PRIMARY KEY (blocker_id, blocked_id),
  KEY idx_blocks_blocked (blocked_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- admin_logs (nhật ký hành động admin; ddl-auto) ---------
CREATE TABLE admin_logs (
  id          VARCHAR(36)  NOT NULL,
  admin_id    VARCHAR(50)  NULL,
  admin_name  VARCHAR(255) NULL,
  action      VARCHAR(40)  NULL,
  target_type VARCHAR(20)  NULL,
  target_id   VARCHAR(50)  NULL,
  detail      VARCHAR(500) NULL,
  created_at  DATETIME     NULL,
  PRIMARY KEY (id),
  KEY idx_adminlog_created (created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- reposts (chia sẻ bài; ddl-auto) -----------------------
CREATE TABLE reposts (
  user_id    VARCHAR(50)  NOT NULL,
  post_id    VARCHAR(50)  NOT NULL,
  note       VARCHAR(500) NULL,
  created_at DATETIME     NULL,
  PRIMARY KEY (user_id, post_id),
  KEY idx_reposts_post (post_id),
  KEY idx_reposts_created (created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- post_hashtags (#chu_de theo bài; ddl-auto) -----------
CREATE TABLE post_hashtags (
  post_id VARCHAR(50) NOT NULL,
  tag     VARCHAR(50) NOT NULL,
  PRIMARY KEY (post_id, tag),
  KEY idx_post_hashtags_tag (tag),
  KEY idx_post_hashtags_post (post_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- notifications (ddl-auto) -----------------------------
CREATE TABLE notifications (
  notification_id VARCHAR(255) NOT NULL,
  recipient_id    VARCHAR(50)  NOT NULL,
  actor_id        VARCHAR(50)  NULL,
  type            VARCHAR(30)  NOT NULL,
  target_id       VARCHAR(50)  NULL,
  ref_id          VARCHAR(50)  NULL,
  message         VARCHAR(255) NULL,
  is_read         INT          NOT NULL DEFAULT 0,
  created_at      DATETIME     NOT NULL,
  PRIMARY KEY (notification_id),
  KEY idx_notif_recipient_read (recipient_id, is_read),
  KEY idx_notif_recipient_created (recipient_id, created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- reports (hàng đợi báo cáo; ddl-auto) -----------------
CREATE TABLE reports (
  report_id   VARCHAR(255) NOT NULL,
  reporter_id VARCHAR(50)  NULL,
  target_type VARCHAR(20)  NULL,
  target_id   VARCHAR(50)  NULL,
  reason      VARCHAR(500) NULL,
  status      VARCHAR(20)  NULL,
  created_at  DATETIME     NULL,
  handled_by  VARCHAR(50)  NULL,
  handled_at  DATETIME     NULL,
  PRIMARY KEY (report_id),
  KEY idx_report_status_created (status, created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- message_reactions (thả cảm xúc tin nhắn; ddl-auto) ---
CREATE TABLE message_reactions (
  message_id VARCHAR(50) NOT NULL,
  user_id    VARCHAR(50) NOT NULL,
  emoji      VARCHAR(16) NULL,
  PRIMARY KEY (message_id, user_id),
  KEY idx_msgreact_message (message_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- ---- bookmarks (lưu bài; ddl-auto) -----------------------
CREATE TABLE bookmarks (
  post_id    VARCHAR(50) NOT NULL,
  user_id    VARCHAR(50) NOT NULL,
  created_at DATETIME    NULL,
  PRIMARY KEY (post_id, user_id),
  KEY idx_bookmark_user_created (user_id, created_at),
  CONSTRAINT fk_bookmarks_post FOREIGN KEY (post_id) REFERENCES posts (post_id),
  CONSTRAINT fk_bookmarks_user FOREIGN KEY (user_id) REFERENCES users (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

SET FOREIGN_KEY_CHECKS = 1;
