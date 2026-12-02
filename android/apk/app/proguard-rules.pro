# R8 规则。这个工程的接触面很小，规则也只需要守住几处：
#
# 1. 组件类 —— AGP 会自动为 AndroidManifest 里声明的 Activity/Service
#    生成 keep 规则，这里再显式写一遍，免得哪天 AGP 的隐式规则变了，
#    出现"装上去点图标就闪退"这种最难查的症状。
# 2. Kotlin 元数据 —— stdlib 里的 reflection 相关字段被裁掉会在某些
#    边界情况抛 NoKotlinReflectionException；本项目没用到 kotlin-reflect，
#    但保留注解是零成本的保险。
# 3. 与 .so 无关 —— libmagpie.so 不是通过 System.loadLibrary 加载的
#    （它是被 ProcessBuilder 当普通进程 exec 的），所以不需要任何 JNI
#    keep 规则。这也是敢开 R8 的主要理由。
# 4. ProcessBuilder / WebView 都是 framework 类，R8 不会裁。

# --- 组件（显式兜底）---------------------------------------------------------
-keep class dev.magpie.gateway.MainActivity { *; }
-keep class dev.magpie.gateway.GatewayService { *; }

# 保留类名，崩溃栈里能直接看懂是哪个类
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# --- Kotlin 元数据 ------------------------------------------------------------
-keep class kotlin.Metadata { *; }
-keepattributes RuntimeVisibleAnnotations,AnnotationDefault,InnerClasses,Signature,EnclosingMethod

# --- 不参与混淆但也不必保留内容 -----------------------------------------------
-dontwarn org.jetbrains.annotations.**

# 本项目没有反射、没有 native 方法、没有 JS 桥接，故无需额外 keep。
# 若以后加了 addJavascriptInterface 或 JNI，必须在此补 @JavascriptInterface
# 所在类与 native 方法签名，否则 release 包会静默失效。
