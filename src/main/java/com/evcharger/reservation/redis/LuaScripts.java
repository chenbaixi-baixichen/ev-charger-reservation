package com.evcharger.reservation.redis;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

public final class LuaScripts {

  private LuaScripts() {}

  public static String load(String classpathLocation) {
    ClassLoader loader = LuaScripts.class.getClassLoader();
    try (InputStream in = loader.getResourceAsStream(classpathLocation)) {
      if (in == null) {
        throw new IllegalStateException("找不到 Lua 脚本: " + classpathLocation);
      }
      return new String(in.readAllBytes(), StandardCharsets.UTF_8);
    } catch (IOException ex) {
      throw new IllegalStateException("读取 Lua 脚本失败: " + classpathLocation, ex);
    }
  }
}
