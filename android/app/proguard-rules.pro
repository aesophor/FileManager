# Flutter
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.**  { *; }
-keep class io.flutter.util.**  { *; }
-keep class io.flutter.view.**  { *; }
-keep class io.flutter.plugins.**  { *; }
-keep class com.open_filex.** { *; }
-keep class com.receive_sharing_intent.** { *; }
-dontwarn io.flutter.embedding.**

# Google Play Core dontwarn rules for F-Droid compatibility
-dontwarn com.google.android.play.core.splitcompat.**
-dontwarn com.google.android.play.core.splitinstall.**
-dontwarn com.google.android.play.core.tasks.**

# device_info_plus
-keep class dev.fluttercommunity.plus.device_info.** { *; }
-dontwarn dev.fluttercommunity.plus.device_info.**

# AndroidX Media / MediaBrowserServiceCompat — must not be obfuscated
-keep class androidx.media.** { *; }
-keep class android.support.v4.media.** { *; }
-dontwarn androidx.media.**


# SMB client (smbj + dcerpc share enumeration)
# mbassador (smbj's event bus) finds @Handler methods by reflection
-keepattributes *Annotation*,Signature
-keep class net.engio.mbassy.** { *; }
-keepclassmembers class * { @net.engio.mbassy.listener.Handler <methods>; }
-dontwarn com.hierynomus.**
-dontwarn com.rapid7.client.dcerpc.**
-dontwarn org.bouncycastle.**
-dontwarn net.engio.mbassy.**
-dontwarn org.slf4j.**
-dontwarn javax.el.**
-dontwarn com.google.errorprone.annotations.**
-dontwarn com.google.j2objc.annotations.**
-dontwarn org.checkerframework.**
-dontwarn javax.annotation.**

# libarchive (RAR / 7z): JNI looks these up by name
-keep class me.zhanghai.android.libarchive.** { *; }
