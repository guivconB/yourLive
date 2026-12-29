# ==============================================================================
# Regras R8 / ProGuard — YourLive (Android 17 / API 37)
# ==============================================================================

# Embedding Flutter & Plugins registrados
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn com.google.android.play.core.**

# RootEncoder 2.8.2 (RTMP/RTMPS sockets, TLS, MediaCodec, VideoSource, AudioSource)
-keep class com.pedro.** { *; }
-keepclassmembers class com.pedro.** { *; }
-dontwarn com.pedro.**

# flutter_secure_storage & Ciphers Android Keystore
-keep class com.it_nomads.fluttersecurestorage.** { *; }
-keepclassmembers class com.it_nomads.fluttersecurestorage.** { *; }
-keep class com.google.crypto.tink.** { *; }
-dontwarn com.google.crypto.tink.**

# Ponte Nativa YourLive, ForegroundService e Compositor OpenGL ES 2.0 / Camera2
-keep class com.yourlive.your_live.MainActivity { *; }
-keep class com.yourlive.your_live.streaming.** { *; }
