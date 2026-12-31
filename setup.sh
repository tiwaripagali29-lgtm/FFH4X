#!/usr/bin/env bash
set -euo pipefail

mkdir -p app/src/main/java/com/example/ffhack
mkdir -p app/src/main/cpp
mkdir -p app/src/main/res/values
mkdir -p app/src/main/res/xml

cat > settings.gradle.kts <<'EOF'
pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "ffhack"
include(":app")
EOF

cat > build.gradle.kts <<'EOF'
plugins {
    id("com.android.application") version "8.2.2" apply false
    id("org.jetbrains.kotlin.android") version "1.9.22" apply false
}
EOF

cat > app/build.gradle.kts <<'EOF'
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.example.ffhack"
    compileSdk = 34
    ndkVersion = "27.3.13750724"

    defaultConfig {
        applicationId = "com.example.ffhack"
        minSdk = 24
        targetSdk = 34
        versionCode = 1
        versionName = "1.0"
        ndk { abiFilters.clear(); abiFilters += listOf("arm64-v8a") }
        externalNativeBuild { cmake { cppFlags += "-std=c++17 -O2 -fvisibility=hidden" } }
    }
    externalNativeBuild { cmake { path = file("src/main/cpp/CMakeLists.txt") } }
    buildTypes {
        debug { ndk { abiFilters.clear(); abiFilters += listOf("arm64-v8a") } }
        release {
            isMinifyEnabled = false
            ndk { abiFilters.clear(); abiFilters += listOf("arm64-v8a") }
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation("androidx.core:core-ktx:1.12.0")
    implementation("androidx.appcompat:appcompat:1.6.1")
}
EOF

cat > app/src/main/AndroidManifest.xml <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">

    <uses-permission android:name="android.permission.SYSTEM_ALERT_WINDOW" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />

    <application
        android:label="Settings"
        android:allowBackup="false"
        android:theme="@android:style/Theme.Material.NoActionBar">

        <activity android:name=".MainActivity" android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>

        <service
            android:name=".OverlayService"
            android:exported="false"
            android:foregroundServiceType="specialUse">
            <property android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
                      android:value="overlay" />
        </service>

        <service
            android:name=".HackAccessibilityService"
            android:exported="false"
            android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE">
            <intent-filter>
                <action android:name="android.accessibilityservice.AccessibilityService" />
            </intent-filter>
            <meta-data android:name="android.accessibilityservice"
                       android:resource="@xml/accessibility_config" />
        </service>

    </application>
</manifest>
EOF

cat > app/src/main/res/values/strings.xml <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="acc_desc">System gesture helper</string>
</resources>
EOF

cat > app/src/main/res/xml/accessibility_config.xml <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<accessibility-service xmlns:android="http://schemas.android.com/apk/res/android"
    android:accessibilityEventTypes="typeWindowStateChanged"
    android:accessibilityFeedbackType="feedbackGeneric"
    android:accessibilityFlags="flagDefault"
    android:canPerformGestures="true"
    android:description="@string/acc_desc" />
EOF

cat > app/src/main/cpp/CMakeLists.txt <<'EOF'
cmake_minimum_required(VERSION 3.22.1)
project(ffhack)
add_library(native SHARED native.cpp)
target_link_libraries(native log)
EOF

cat > app/src/main/cpp/native.cpp <<'EOF'
#include <jni.h>
#include <android/log.h>
#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <sys/ptrace.h>
#include <sys/wait.h>

static pid_t g_pid = -1;
static int   g_mem = -1;

extern "C" JNIEXPORT jint JNICALL
Java_com_example_ffhack_NativeBridge_attach(JNIEnv* env, jobject, jstring jpkg) {
    const char* pkg = env->GetStringUTFChars(jpkg, nullptr);
    DIR* d = opendir("/proc");
    if (!d) { env->ReleaseStringUTFChars(jpkg, pkg); return -1; }
    pid_t found = -1;
    dirent* e;
    while ((e = readdir(d))) {
        if (e->d_type != DT_DIR) continue;
        if (!atoi(e->d_name)) continue;
        char path[256], cmd[256];
        snprintf(path, sizeof(path), "/proc/%s/cmdline", e->d_name);
        int fd = open(path, O_RDONLY);
        if (fd < 0) continue;
        ssize_t n = read(fd, cmd, sizeof(cmd) - 1);
        close(fd);
        if (n <= 0) continue;
        cmd[n] = 0;
        if (strstr(cmd, pkg)) { found = atoi(e->d_name); break; }
    }
    closedir(d);
    env->ReleaseStringUTFChars(jpkg, pkg);
    if (found < 0) return -2;
    g_pid = found;
    char mem[64];
    snprintf(mem, sizeof(mem), "/proc/%d/mem", g_pid);
    g_mem = open(mem, O_RDWR);
    if (g_mem >= 0) return 0;
    if (ptrace(PTRACE_ATTACH, g_pid, 0, 0) < 0) return -3;
    waitpid(g_pid, nullptr, 0);
    g_mem = open(mem, O_RDWR);
    return g_mem < 0 ? -4 : 0;
}

extern "C" JNIEXPORT void JNICALL
Java_com_example_ffhack_NativeBridge_detach(JNIEnv*, jobject) {
    if (g_mem >= 0) { close(g_mem); g_mem = -1; }
    if (g_pid > 0) { ptrace(PTRACE_DETACH, g_pid, 0, 0); g_pid = -1; }
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_example_ffhack_NativeBridge_getModuleBase(JNIEnv* env, jobject, jstring jname) {
    if (g_pid < 0) return 0;
    const char* name = env->GetStringUTFChars(jname, nullptr);
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/maps", g_pid);
    FILE* f = fopen(path, "r");
    unsigned long base = 0;
    if (f) {
        char line[512];
        while (fgets(line, sizeof(line), f)) {
            if (strstr(line, name)) { sscanf(line, "%lx", &base); break; }
        }
        fclose(f);
    }
    env->ReleaseStringUTFChars(jname, name);
    return static_cast<jlong>(base);
}

extern "C" JNIEXPORT jint JNICALL
Java_com_example_ffhack_NativeBridge_readInt(JNIEnv*, jobject, jlong addr) {
    if (g_mem < 0) return 0;
    int v = 0; pread(g_mem, &v, sizeof(v), addr); return v;
}

extern "C" JNIEXPORT jfloat JNICALL
Java_com_example_ffhack_NativeBridge_readFloat(JNIEnv*, jobject, jlong addr) {
    if (g_mem < 0) return 0.0f;
    float v = 0; pread(g_mem, &v, sizeof(v), addr); return v;
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_example_ffhack_NativeBridge_readLong(JNIEnv*, jobject, jlong addr) {
    if (g_mem < 0) return 0;
    long v = 0; pread(g_mem, &v, sizeof(v), addr); return static_cast<jlong>(v);
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_example_ffhack_NativeBridge_writeFloat(JNIEnv*, jobject, jlong addr, jfloat val) {
    if (g_mem < 0) return JNI_FALSE;
    float v = val;
    return pwrite(g_mem, &v, sizeof(v), addr) == sizeof(v) ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_example_ffhack_NativeBridge_isCompromised(JNIEnv*, jobject) {
    FILE* f = fopen("/proc/self/status", "r");
    if (f) {
        char line[256];
        while (fgets(line, sizeof(line), f)) {
            if (strncmp(line, "TracerPid:", 10) == 0) {
                int pid = atoi(line + 10);
                fclose(f);
                if (pid != 0) return JNI_TRUE;
                break;
            }
        }
        if (f) fclose(f);
    }
    if (access("/dev/qemu_pipe", F_OK) == 0) return JNI_TRUE;
    return JNI_FALSE;
}
EOF

cat > app/src/main/java/com/example/ffhack/MainActivity.kt <<'EOF'
package com.example.ffhack

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.app.*
import android.content.Context
import android.content.Intent
import android.graphics.*
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.provider.Settings
import android.view.*
import android.view.accessibility.AccessibilityEvent
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.NotificationCompat

object HackState {
    @Volatile var espEnabled = false
    @Volatile var aimbotEnabled = false
    @Volatile var antiBanEnabled = true
    @Volatile var il2cppBase: Long = 0
    @Volatile var entityListOffset: Long = 0x0
    @Volatile var viewMatrixOffset: Long = 0x0
    @Volatile var entityPosOffset: Long = 0x0
    @Volatile var entityStride: Long = 0x0
    @Volatile var entityCount: Int = 0
}

object NativeBridge {
    init { System.loadLibrary("native") }
    external fun attach(pkg: String): Int
    external fun detach()
    external fun getModuleBase(name: String): Long
    external fun readInt(addr: Long): Int
    external fun readFloat(addr: Long): Float
    external fun readLong(addr: Long): Long
    external fun writeFloat(addr: Long, value: Float): Boolean
    external fun isCompromised(): Boolean
}

class MainActivity : AppCompatActivity() {
    override fun onCreate(s: Bundle?) {
        super.onCreate(s)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(48, 96, 48, 48)
        }
        root.addView(TextView(this).apply { text = "FF Hack — setup"; textSize = 22f })
        root.addView(Button(this).apply {
            text = "1. Overlay permission"
            setOnClickListener {
                startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:$packageName")))
            }
        })
        root.addView(Button(this).apply {
            text = "2. Accessibility service"
            setOnClickListener {
                startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            }
        })
        root.addView(Button(this).apply {
            text = "3. Start overlay"
            setOnClickListener {
                if (Settings.canDrawOverlays(this@MainActivity)) {
                    val i = Intent(this@MainActivity, OverlayService::class.java)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                        startForegroundService(i) else startService(i)
                    finish()
                }
            }
        })
        setContentView(root)
    }
}

class OverlayService : Service() {
    private lateinit var wm: WindowManager
    private var esp: EspView? = null
    private var panel: PanelView? = null

    override fun onCreate() {
        super.onCreate()
        wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        startForeground(1, buildNotif())
        if (HackState.antiBanEnabled && NativeBridge.isCompromised()) { stopSelf(); return }
        if (NativeBridge.attach("com.dts.freefireth") == 0)
            HackState.il2cppBase = NativeBridge.getModuleBase("libil2cpp.so")
        addOverlays()
    }

    private fun buildNotif(): Notification {
        val ch = "ffhack"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(ch) == null)
                nm.createNotificationChannel(NotificationChannel(ch, "FF",
                    NotificationManager.IMPORTANCE_LOW))
        }
        return NotificationCompat.Builder(this, ch)
            .setContentTitle("FF Hack").setContentText("running")
            .setSmallIcon(android.R.drawable.ic_menu_view).build()
    }

    private fun addOverlays() {
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else WindowManager.LayoutParams.TYPE_PHONE

        esp = EspView(this).also {
            val lp = WindowManager.LayoutParams(
                WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.MATCH_PARENT, type,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT)
            lp.gravity = Gravity.TOP or Gravity.START
            wm.addView(it, lp)
        }
        panel = PanelView(this).also {
            val lp = WindowManager.LayoutParams(
                WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.WRAP_CONTENT, type,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
                PixelFormat.TRANSLUCENT)
            lp.gravity = Gravity.TOP or Gravity.START
            lp.x = 40; lp.y = 200
            wm.addView(it, lp)
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        esp?.let { wm.removeView(it) }
        panel?.let { wm.removeView(it) }
        NativeBridge.detach()
    }
    override fun onBind(i: Intent?): IBinder? = null
}

class PanelView(c: Context) : LinearLayout(c) {
    private var dx = 0f; private var dy = 0f
    init {
        orientation = VERTICAL
        setBackgroundColor(Color.argb(200, 20, 20, 20))
        setPadding(24, 24, 24, 24)
        addView(toggle("ESP", HackState.espEnabled) { HackState.espEnabled = it })
        addView(toggle("Aimbot", HackState.aimbotEnabled) { HackState.aimbotEnabled = it })
        addView(toggle("Anti-Ban", HackState.antiBanEnabled) { HackState.antiBanEnabled = it })
        setOnTouchListener { _, ev ->
            when (ev.action) {
                MotionEvent.ACTION_DOWN -> {
                    dx = ev.rawX - x; dy = ev.rawY - y; false
                }
                MotionEvent.ACTION_MOVE -> {
                    val lp = layoutParams as WindowManager.LayoutParams
                    lp.x = (ev.rawX - dx).toInt(); lp.y = (ev.rawY - dy).toInt()
                    (context.getSystemService(Context.WINDOW_SERVICE) as WindowManager)
                        .updateViewLayout(this, lp)
                    true
                }
                else -> false
            }
        }
    }
    private fun toggle(label: String, initial: Boolean, onChange: (Boolean) -> Unit): Button {
        var st = initial
        return Button(context).apply {
            text = "$label: ${if (st) "ON" else "OFF"}"
            setOnClickListener {
                st = !st
                text = "$label: ${if (st) "ON" else "OFF"}"
                onChange(st)
            }
        }
    }
}

class EspView(c: Context) : View(c) {
    private val box = Paint().apply {
        color = Color.RED; style = Paint.Style.STROKE; strokeWidth = 3f
    }
    private val txt = Paint().apply { color = Color.YELLOW; textSize = 26f }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (!HackState.espEnabled && !HackState.aimbotEnabled) return
        if (HackState.il2cppBase == 0L) return

        val m = FloatArray(16)
        for (i in 0..15)
            m[i] = NativeBridge.readFloat(HackState.il2cppBase + HackState.viewMatrixOffset + i * 4L)
        val w = width.toFloat(); val h = height.toFloat()
        val cx = w / 2f; val cy = h / 2f

        var best: Pair<Float, Float>? = null
        var bestD = 1e9f
        for (e in entities()) {
            val p = worldToScreen(e.x, e.y, e.z, m, w, h) ?: continue
            if (HackState.espEnabled) {
                val bh = 120f / e.dist.coerceAtLeast(1f) * 100f
                val bw = bh * 0.5f
                canvas.drawRect(p.first - bw / 2, p.second - bh,
                    p.first + bw / 2, p.second, box)
                canvas.drawText("${e.dist.toInt()}m", p.first - 20, p.second + 26, txt)
            }
            if (HackState.aimbotEnabled) {
                val d = (p.first - cx) * (p.first - cx) + (p.second - cy) * (p.second - cy)
                if (d < bestD) { bestD = d; best = p }
            }
        }
        if (HackState.aimbotEnabled && best != null && bestD < 600f * 600f) {
            HackAccessibilityService.instance?.aimTo(best.first, best.second)
        }
        invalidate()
    }

    private fun entities(): List<Entity> {
        return emptyList()
    }

    private fun worldToScreen(wx: Float, wy: Float, wz: Float,
                              m: FloatArray, w: Float, h: Float): Pair<Float, Float>? {
        val x = m[0] * wx + m[4] * wy + m[8] * wz + m[12]
        val y = m[1] * wx + m[5] * wy + m[9] * wz + m[13]
        val ww = m[3] * wx + m[7] * wy + m[11] * wz + m[15]
        if (ww < 0.01f) return null
        return Pair((x / ww * 0.5f + 0.5f) * w, (-y / ww * 0.5f + 0.5f) * h)
    }

    data class Entity(val x: Float, val y: Float, val z: Float, val dist: Float)
}

class HackAccessibilityService : AccessibilityService() {
    companion object { var instance: HackAccessibilityService? = null }

    override fun onServiceConnected() { instance = this }
    override fun onAccessibilityEvent(e: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    fun aimTo(x: Float, y: Float) {
        val p = Path()
        val cx = resources.displayMetrics.widthPixels / 2f
        val cy = resources.displayMetrics.heightPixels / 2f
        p.moveTo(cx, cy); p.lineTo(x, y)
        dispatchGesture(GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(p, 0, 40))
            .build(), null, null)
    }

    override fun onDestroy() { instance = null; super.onDestroy() }
}
EOF

echo "[+] project generated"

# generate gradle wrapper (uses the pinned 8.7 from setup-gradle)
gradle wrapper --gradle-version 8.7

echo "[+] wrapper generated"
