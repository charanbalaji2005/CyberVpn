# WireGuard tunnel library: JNI entry points + classes read reflectively by
# MainActivity (Statistics/PeerStats, BackendException, BadConfigException).
-keep class com.wireguard.** { *; }
-dontwarn com.wireguard.**
