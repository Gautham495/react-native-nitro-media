# react-native-nitro-media consumer rules (applied to apps that minify).
#
# Nitro's generated classes carry their own @Keep/@DoNotStrip annotations and
# Media3 / ExifInterface ship their own consumer rules, so the only thing to
# protect here is the class whose methods are bound by name from JNI.
-keep class com.margelo.nitro.media.LameEncoder { *; }
-keep class com.margelo.nitro.media.HybridMedia { *; }
