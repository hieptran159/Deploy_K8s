package com.didan.social.socket;

import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Component;

import java.util.ArrayList;
import java.util.Collection;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/** Presence trong RAM (socket chạy 1 instance). Logic tách ra từ SocketModule. */
@Component
@ConditionalOnProperty(name = "app.socket.store", havingValue = "memory", matchIfMissing = true)
public class InMemoryPresenceRegistry implements PresenceRegistry {

    private static final long ONLINE_TTL_MS = 45_000L;
    private final ConcurrentHashMap<String, Long> lastSeen = new ConcurrentHashMap<>();

    @Override
    public boolean isOnline(String userId) {
        Long ts = lastSeen.get(userId);
        return ts != null && System.currentTimeMillis() - ts <= ONLINE_TTL_MS;
    }

    @Override
    public boolean markOnline(String userId) {
        if (userId == null) return false;
        boolean was = isOnline(userId);
        lastSeen.put(userId, System.currentTimeMillis());
        return !was;
    }

    @Override
    public boolean markOffline(String userId) {
        if (userId == null) return false;
        return lastSeen.remove(userId) != null;
    }

    @Override
    public Collection<String> reapExpired() {
        long now = System.currentTimeMillis();
        Collection<String> gone = new ArrayList<>();
        for (Map.Entry<String, Long> e : lastSeen.entrySet()) {
            if (now - e.getValue() > ONLINE_TTL_MS && lastSeen.remove(e.getKey()) != null) {
                gone.add(e.getKey());
            }
        }
        return gone;
    }
}
