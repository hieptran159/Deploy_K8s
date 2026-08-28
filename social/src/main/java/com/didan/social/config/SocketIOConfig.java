package com.didan.social.config;

import com.corundumstudio.socketio.SocketIOServer;
import com.corundumstudio.socketio.store.RedissonStoreFactory;
import org.redisson.Redisson;
import org.redisson.api.RedissonClient;
import org.redisson.config.Config;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.util.StringUtils;

@Configuration
public class SocketIOConfig {
    private static final Logger logger = LoggerFactory.getLogger(SocketIOConfig.class);

    @Value("${socket-server.port}")
    private Integer port;
    @Value("${socket-server.host}")
    private String host;

    @Value("${spring.data.redis.host:}")
    private String redisHost;
    @Value("${spring.data.redis.port:6379}")
    private int redisPort;
    @Value("${spring.data.redis.password:}")
    private String redisPassword;
    @Value("${spring.data.redis.database:0}")
    private int redisDatabase;

    /**
     * RedissonClient dùng cho netty-socketio store (và {@code RedisPresenceRegistry}).
     * Chỉ tồn tại khi {@code app.socket.store=redisson}.
     */
    @Bean(destroyMethod = "shutdown")
    @ConditionalOnProperty(name = "app.socket.store", havingValue = "redisson")
    public RedissonClient socketRedissonClient() {
        if (!StringUtils.hasText(redisHost)) {
            throw new IllegalStateException("app.socket.store=redisson nhưng thiếu spring.data.redis.host (SPRING_DATA_REDIS_HOST)");
        }
        Config config = new Config();
        var single = config.useSingleServer()
                .setAddress("redis://" + redisHost + ":" + redisPort)
                .setDatabase(redisDatabase);
        if (StringUtils.hasText(redisPassword)) {
            single.setPassword(redisPassword);
        }
        logger.info("Socket.IO store = redisson ({}:{})", redisHost, redisPort);
        return Redisson.create(config);
    }

    @Bean
    public SocketIOServer socketIOServer(ObjectProvider<RedissonClient> redissonProvider) {
        com.corundumstudio.socketio.Configuration config = new com.corundumstudio.socketio.Configuration();
        config.setHostname(host);
        config.setPort(port);
        RedissonClient redisson = redissonProvider.getIfAvailable();
        if (redisson != null) {
            // Phòng chat / broadcast / session đồng bộ qua Redis pub-sub -> chạy nhiều instance được.
            config.setStoreFactory(new RedissonStoreFactory(redisson));
        }
        return new SocketIOServer(config);
    }
}
