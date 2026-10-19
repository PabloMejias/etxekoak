package com.familymesh.family_mesh

import android.content.Context
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import java.lang.ref.WeakReference

class MainActivity : FlutterActivity() {

    /** La Activity se engancha al motor compartido en lugar de crear uno propio. */
    override fun provideFlutterEngine(context: Context): FlutterEngine {
        return EngineHolder.getOrCreate(context)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        NativeChannels.currentActivity = WeakReference(this)
    }

    override fun onResume() {
        super.onResume()
        NativeChannels.currentActivity = WeakReference(this)
    }

    override fun onDestroy() {
        val closingForGood = isFinishing && !isChangingConfigurations
        if (NativeChannels.currentActivity?.get() === this) {
            NativeChannels.currentActivity = null
        }
        super.onDestroy()
        if (closingForGood) {
            EngineHolder.destroyIfIdle()
        }
    }
}
