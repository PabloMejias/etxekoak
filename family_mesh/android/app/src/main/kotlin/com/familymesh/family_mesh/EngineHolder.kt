package com.familymesh.family_mesh

import android.content.Context
import com.familymesh.family_mesh.service.HubForegroundService
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * Motor Flutter único por proceso, compartido entre la Activity y el servicio 24/7.
 *
 * Con un motor ligado solo a la Activity, al cerrarla se destruía el código Dart
 * (servidor del Hub, enrutador uSMS...) aunque el Foreground Service siguiera vivo,
 * y los SMS entrantes se perdían. El servicio crea (o reutiliza) este motor, de modo
 * que el Hub funciona con la pantalla apagada y tras un reinicio del teléfono.
 */
object EngineHolder {
    const val ENGINE_ID = "family_mesh_main"

    @Synchronized
    fun getOrCreate(context: Context): FlutterEngine {
        FlutterEngineCache.getInstance().get(ENGINE_ID)?.let { return it }

        val appContext = context.applicationContext
        val engine = FlutterEngine(appContext)
        // Los canales se registran antes de arrancar Dart para que main() pueda usarlos
        NativeChannels.register(engine, appContext)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        return engine
    }

    /** Libera el motor si no hay servicio del Hub que lo necesite. */
    @Synchronized
    fun destroyIfIdle() {
        if (HubForegroundService.isRunning) return
        val engine = FlutterEngineCache.getInstance().get(ENGINE_ID) ?: return
        FlutterEngineCache.getInstance().remove(ENGINE_ID)
        engine.destroy()
    }
}
