package com.evcharger.reservation.config;

import java.time.Duration;
import org.apache.commons.pool2.impl.GenericObjectPoolConfig;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import redis.clients.jedis.Connection;
import redis.clients.jedis.DefaultJedisClientConfig;
import redis.clients.jedis.HostAndPort;
import redis.clients.jedis.JedisClientConfig;
import redis.clients.jedis.JedisPooled;

@Configuration
public class RedisConfig {

  @Bean(destroyMethod = "close")
  public JedisPooled jedisPooled(
      @Value("${redis.host}") String host,
      @Value("${redis.port}") int port,
      @Value("${redis.database}") int database,
      @Value("${redis.password:}") String password,
      @Value("${redis.timeout-ms:2000}") int timeoutMs,
      @Value("${redis.pool.max-total:32}") int maxTotal,
      @Value("${redis.pool.max-wait-ms:2000}") int maxWaitMs) {
    GenericObjectPoolConfig<Connection> pool = new GenericObjectPoolConfig<>();
    pool.setMaxTotal(maxTotal);
    pool.setMaxWait(Duration.ofMillis(maxWaitMs));
    JedisClientConfig clientConfig = DefaultJedisClientConfig.builder()
        .database(database)
        .password(password == null || password.isBlank() ? null : password)
        .connectionTimeoutMillis(timeoutMs)
        .socketTimeoutMillis(timeoutMs)
        .build();
    return new JedisPooled(pool, new HostAndPort(host, port), clientConfig);
  }
}
