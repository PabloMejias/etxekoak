# PROYECTO: "FamilyMesh" — Chat familiar entre smartphones y móviles básicos (v2)

> **v2 (2026-11):** reestructurado para que **cualquier hogar sin conocimientos técnicos** pueda montarlo.
> Se simplifica todo alrededor de un único Home Hub y se automatiza la puesta en marcha.
> La versión anterior del plan está en el historial de git (commit `5b048e9`).

## 0. INSTRUCCIONES PARA EL AGENTE DE IA DEL IDE
El usuario no programa. Tú eres el arquitecto y desarrollador principal.
1. **Autonomía total:** ejecuta comandos, crea archivos, configura permisos y escribe código completo (sin `// TODO`).
2. **Fase por fase:** al terminar cada paso ejecuta `flutter analyze` y `flutter test`; no pases de fase sin que todo esté en verde.
3. **Interfaz en español.**
4. **Principio rector:** si una familia tiene que entender algo técnico para que funcione, es un fallo de diseño. Lo que pueda comprobarse solo, se comprueba solo.

---

## 1. PRINCIPIOS DE DISEÑO

1. **El Hub es la única fuente de verdad.** Un móvil Android viejo con SIM, enchufado en casa. Guarda todo, ordena todo y es **el único que envía SMS a los Nokia** (Kids solo envía SMS al Hub cuando se queda sin datos). Los demás dispositivos son pantallas de ese Hub.
2. **El niño nunca tiene un smartphone libre.** O un **Nokia**, cuya interfaz es el SMS (sin app, sin Bluetooth: solo un contacto llamado "FAMILIA"), o un **Android capado** con FamilyMesh Kids, que solo permite hablar con la familia.
3. **La familia nunca ve nada técnico.** Firebase, claves de Apple y el relé los configura el **publicador** (nosotros) una sola vez. Cada hogar solo instala, escanea un QR y responde "OK".
4. **Gastar pocos SMS.** Cada SMS puede costar dinero y Android limita los envíos automáticos: el sistema agrupa, presupuesta y prioriza.
5. **Autorreparación.** El Hub vigila su propia salud y avisa a los padres antes de que algo falle.

---

## 2. ARQUITECTURA

```
              ┌──────────── Relé cifrado (1 para todas las familias, lo mantiene el publicador) ───┐
              │  solo reenvía tramas cifradas con la clave familiar + avisos push sin contenido    │
              └──────▲───────────────────────────────────────────────▲─────────────────────────────┘
                     │ fuera de casa                                  │ conexión saliente permanente
 📱 App FamilyMesh ──┤                                                │ (sin abrir puertos del router)
 (padres) y           └────── Wi-Fi de casa (directo) ──────► 🏠 FamilyMesh Hub (Android viejo + SIM)
 🧒 FamilyMesh Kids                                              única fuente de verdad · emisor de SMS
 (Android capado; sin datos → SMS al Hub)                                │ SMS
                                                                   📟 Nokia de cada hijo
```

### 2.1 Tres apps desde un mismo código (flavors de Flutter)
| App | Identificador | Dónde se instala | Distribución |
|---|---|---|---|
| **FamilyMesh** | iOS `com.familymesh.app` · Android `com.familymesh.app` (confirmado) | Móviles de los padres | App Store y Google Play. **Sin permisos de SMS** |
| **FamilyMesh Kids** | Android `com.familymesh.kids` | Android (viejo) de un hijo, convertido en **móvil capado** | Se instala sola al configurar el móvil de fábrica con un QR (sección 3.1). APK servido desde el servidor del publicador, firmado por el desarrollador verificado. **No pasa por Google Play** |
| **FamilyMesh Hub** | Android `com.familymesh.hub` | El móvil viejo con SIM | **Google Play** como **app de SMS predeterminada** (caso permitido por la política de permisos SMS). Plan B: APK firmado por el desarrollador verificado |

### 2.2 Roles (solo tres, sin asignación manual)
- **Hub:** lo decide la app que se instala (FamilyMesh Hub).
- **Padre:** quien escanea el QR del Hub con la app FamilyMesh.
- **Hijo:** con Nokia (se da de alta por SMS) o con Android capado (FamilyMesh Kids, instalado con el QR de fábrica). **Los dos tipos son parte del producto desde la primera versión.**

### 2.3 Datos
- El Hub asigna a cada mensaje un **número de secuencia**: es el orden oficial y el cursor de sincronización.
- Los mensajes llevan un **id generado por quien los escribe** (UUID), así que reenviarlos es inofensivo (idempotencia).
- Contactos, grupos y lista blanca se cambian mediante **órdenes al Hub**, que es el único que escribe. Sin fusiones CRDT de directorio.
- Todos los móviles de padres guardan una **copia completa**: sirve como copia de seguridad del Hub.

### 2.4 Red
- **En casa:** WebSocket directo al Hub (IP del QR; si cambia, se redescubre con la baliza UDP).
- **Fuera de casa:** a través del relé. El Hub mantiene una conexión de salida permanente con él, así que no hay que tocar el router.
- **Todas las tramas van cifradas de extremo a extremo** (AES-256-GCM con la clave familiar del QR). El relé no puede leerlas ni falsificarlas: solo ve qué dispositivo de qué familia habla y cuándo.
- **Si el relé cae:** en casa todo sigue funcionando y los SOS siguen saliendo por SMS.

### 2.5 Avisos push
- El relé envía avisos **sin contenido** ("Nuevo mensaje de la familia"). El contenido se descarga cifrado al abrir la app.
- **iPhone:** APNs directo desde el relé con la clave `.p8` del publicador (no hace falta Firebase).
- **Android:** Firebase Cloud Messaging (gratis), con una credencial de servicio en el relé.
- El relé avisa también a los padres si el Hub lleva **10 minutos desconectado**.

---

## 3. PUESTA EN MARCHA AUTOMATIZADA

| Quién | Qué hace la familia | Qué hace el sistema solo |
|---|---|---|
| **Hub** (~5 min) | Instala FamilyMesh Hub desde Google Play y sigue un asistente con casillas que se ponen en verde | Detecta la SIM y su número (si el operador no lo expone, lo pide una vez); pide ser app de SMS predeterminada; guía los ajustes de batería **según la marca** (Samsung, Xiaomi, Huawei, Oppo...) con enlaces directos a cada pantalla y comprueba lo que se pueda comprobar; registra la familia en el relé; muestra el QR |
| **Padre** (~1 min) | Instala la app de la tienda, escanea el QR y acepta notificaciones | Abre el SMS con un código ya escrito hacia el número del Hub. Al enviarlo, el Hub **aprende el número del padre y prueba que el SMS funciona** en los dos sentidos |
| **Hijo con Nokia** (~30 s) | Un padre escribe nombre y número en la app | El Hub envía: *"Hola Lucas, guarda este número como FAMILIA y responde OK"*. Al responder OK queda dado de alta y recibe los atajos de sus grupos |
| **Hijo con Android capado** (~10 min) | Restablece de fábrica el Android, toca 6 veces la pantalla de bienvenida y escanea el QR que muestra la app del padre | Android descarga e instala FamilyMesh Kids como **dueña del dispositivo** y queda bloqueado (ver 3.1) |
| **Restaurar Hub** | Instala FamilyMesh Hub en otro móvil, elige "Restaurar" y un padre escanea | Copia la familia completa desde el móvil del padre |

### 3.1 FamilyMesh Kids: el Android capado (punto fuerte del producto)
**Instalación sin ordenador** con el método de Android para móviles de empresa (aprovisionamiento por QR, Android 7 o superior):
1. En la app del padre: *Añadir hijo → Tiene un Android*. La app genera un **QR de aprovisionamiento** con: dirección de descarga del APK de Kids, huella de su firma, Wi-Fi de casa y un **código de invitación de un solo uso** de la familia.
2. El padre restablece de fábrica el Android y **toca 6 veces** la pantalla de bienvenida: se abre el lector de QR del sistema.
3. Android se conecta al Wi-Fi, descarga Kids, la convierte en **Device Owner** y la abre. Kids se une a la familia con el código de invitación, sin más pasos.

**Qué queda bloqueado (gracias a Device Owner):** launcher propio con pantalla fija (lock task); sin Play Store ni instalación de apps; sin restablecer de fábrica, sin modo seguro, sin opciones de desarrollador ni depuración USB; sin añadir cuentas; ajustes del sistema ocultos. El niño solo ve: **Chat familiar, Llamar a la familia, SOS y Cámara**.

**Funciones:**
- Chat por Wi-Fi o datos (Hub en casa, relé fuera). **Sin datos, cambia solo a SMS** dirigidos al Hub (Kids puede concederse a sí misma el permiso de SMS al ser dueña del dispositivo).
- Llamadas solo a contactos de la lista blanca; las entrantes de números desconocidos se rechazan.
- SOS con ubicación (Kids puede activarse a sí misma el permiso de ubicación).
- Cámara local; enviar fotos al chat queda para después del MVP (los adjuntos aún no se sincronizan).
- **Actualizaciones silenciosas:** como dueña del dispositivo, Kids se actualiza sola desde el servidor del publicador.
- **Liberar el móvil** (cuando el niño crezca): desde la app del padre, con confirmación; Kids borra el móvil y lo deja de fábrica.
- PIN parental para tareas de mantenimiento en el propio móvil (Wi-Fi, brillo).

**Plan B** (si en alguna marca falla el QR de fábrica): programa de escritorio para Mac y Windows que hace lo mismo por cable con `adb`. Solo se desarrollaría si la Fase 1 demuestra que hace falta: exige activar la depuración USB a mano, drivers en Windows y firma de código de pago en Windows.

---

## 4. CAPA DE SMS DEL HUB
- **Resumen:** los mensajes que llegan al mismo niño en una ventana de 2 minutos se agrupan en un único SMS de 160 septetos GSM-7: `[Casa] Mama: ya voy / Papa: ok (+2)`.
- **Presupuesto mensual** configurable. Al acercarse al tope solo salen mensajes directos y SOS. Contador visible en la app.
- **Horas de silencio** y **grupos elegidos por cada niño**.
- **Ritmo de envío** por debajo del límite de Android (por defecto unos 30 SMS cada 30 min; verificar en la Fase 1 si siendo app predeterminada cambia).
- **Confirmación real** de cada envío (`sentIntent`), cola persistente y reintento solo si es seguro.
- **Enrutador de entrada** (ya implementado): atajo de grupo (`F hola`), ventana de contexto (responde al último grupo que le escribió) y SOS.
- **Comandos del niño:** `AYUDA` (menú y atajos), `GRUPOS`, `SOS`. Una "S" suelta nunca es SOS.
- **SOS:** aviso push inmediato a todos los padres **y SMS a cada padre** (por si no tienen datos).

---

## 5. SALUD Y MANTENIMIENTO AUTOMÁTICO DEL HUB
- **Vigilancia continua:** SIM presente, señal, fallos de envío, conexión con el relé, espacio libre.
- **Temperatura de la batería:** por encima de 45 °C avisa a los padres (riesgo de batería hinchada). En el asistente se recomienda activar el límite de carga si el móvil lo tiene.
- **Informe al abrir la app de padres:** "Hub OK · última señal hace 1 min · 42 SMS este mes".
- **Actualizaciones:** el Hub comprueba si hay versión nueva y la ofrece con un toque.
- **Arranque tras reinicio o apagón** (ya implementado: `BootReceiver` + servicio `specialUse` + motor Flutter compartido).

---

## 6. CONFIGURACIÓN ÚNICA DEL PUBLICADOR
Se hace **una sola vez** y la guía `tools/publisher/setup.sh` (`--check` solo comprueba). Los secretos se guardan en `secrets/` (excluido de git).

| Paso | Cómo | Resultado |
|---|---|---|
| Cuenta Apple Developer | Ya disponible (equipo `NFSYTLKB57`) | — |
| Cuenta Google Play Console | Ya disponible. Cubre también la verificación de desarrollador que Google exigirá en 2027 a los APKs instalados fuera de la tienda | — |
| Ficha de FamilyMesh Hub en Play | Play Console → crear app `com.familymesh.hub` → declarar permisos SMS como **app de SMS predeterminada** | Hub publicable en Play |
| App ID con Push Notifications | developer.apple.com → Identifiers → `com.familymesh.app` con *Push Notifications* | Bundle ID registrado |
| Clave APNs | developer.apple.com → Keys → nueva clave con *APNs* → descargar `.p8` (solo se puede una vez) | `secrets/apns/AuthKey_<KEYID>.p8` + Key ID |
| Proyecto Firebase | `firebase projects:create` (automático) | Proyecto para FCM |
| App Android en Firebase | `firebase apps:create` + `firebase apps:sdkconfig` (automático) | `secrets/google-services.json` |
| Credencial de servicio FCM | Consola Firebase → Configuración → Cuentas de servicio → Generar clave | `secrets/fcm-service-account.json` |
| Relé | Servidor pequeño de pago (~5 €/mes) con HTTPS. No usar un servidor doméstico: si cae, se quedan sin avisos todas las familias | `secrets/relay.env` |
| Clave de firma de FamilyMesh Kids | Keystore propio (no Play App Signing: el APK se sirve desde nuestro servidor). Su huella SHA-256 va en el QR de aprovisionamiento. **Si se pierde, los móviles ya capados no pueden actualizarse** | `secrets/kids-release.jks` + copia de seguridad fuera del ordenador |
| Descarga de Kids | El relé (o el mismo servidor) sirve el APK firmado por HTTPS y su versión actual para las actualizaciones silenciosas | URL estable del APK |
| App Android de Kids en Firebase | Igual que la app de padres, para que Kids reciba avisos | Avisos en Kids |

Costes recurrentes del publicador: Apple 99 €/año + relé ~5 €/mes. FCM es gratis; la cuenta de Google Play ya está pagada.

**Modelo: gratis para las familias**, sin anuncios, sin pagos dentro de la app y sin analítica de terceros. Consecuencias de diseño:
- El relé debe ser **barato y difícil de abusar**: límites por familia (tramas por minuto, avisos push por hora, tamaño máximo de trama) y cola limitada para dispositivos desconectados. Las tramas no se guardan más de 7 días.
- La política de privacidad (obligatoria en ambas tiendas) es sencilla: no se venden ni analizan datos; el relé solo ve tramas cifradas y metadatos técnicos (identificadores de dispositivo, tokens de avisos, horas de conexión).
- Si en el futuro el coste crece, la opción prevista es un botón de donación voluntaria, nunca funciones de pago.

**Ojo:** si la cuenta de Play es personal y se creó después de noviembre de 2023, Google exige una prueba cerrada con al menos 12 personas durante 14 días antes de publicar en producción. El piloto de la Fase 5 debe servir para cumplirlo.

**Coste para cada familia:** la línea SIM del Hub (con SMS ilimitados) + un móvil Android 8 o superior que ya tengan. Los Nokia de los hijos también gastan SMS al responder.

---

## 7. ESTRUCTURA DEL CÓDIGO

```text
TheThingChatApp/
├── family_mesh/                  # Flutter: una base de código, dos flavors
│   ├── lib/
│   │   ├── shared/               # Protocolo, cifrado de tramas, códec GSM-7, modelos, caché local
│   │   ├── hub/                  # Solo flavor Hub
│   │   │   ├── sms/              # Cola, resumen, presupuesto, ritmo, enrutador, comandos
│   │   │   ├── server/           # WebSocket local + enlace saliente con el relé
│   │   │   ├── directory/        # Familia, grupos, lista blanca, altas por SMS
│   │   │   ├── health/           # Vigilancia de salud y alertas
│   │   │   └── setup/            # Asistente de puesta en marcha por marca de móvil
│   │   ├── family/               # Solo flavor FamilyMesh (padres)
│   │   │   ├── pairing/          # QR + verificación del número por SMS
│   │   │   ├── chat/             # Chats y grupos
│   │   │   └── admin/            # Añadir hijos (Nokia o Android), QR de aprovisionamiento, grupos, lista blanca, presupuesto
│   │   ├── kids/                 # Solo flavor Kids
│   │   │   ├── provisioning/     # Alta tras el QR de fábrica (código de invitación)
│   │   │   ├── launcher/         # Pantalla fija: Chat, Llamar, SOS, Cámara
│   │   │   ├── policy/           # Restricciones de Device Owner, lista blanca de llamadas
│   │   │   └── updates/          # Actualización silenciosa desde el servidor
│   │   ├── main_hub.dart
│   │   ├── main_family.dart
│   │   └── main_kids.dart
│   └── android/ ios/             # SMS en Hub y Kids; Device Owner solo en Kids; iOS solo en FamilyMesh
├── relay/                        # Servidor del relé en Dart (reutiliza shared/)
├── tools/publisher/              # Asistente de configuración del publicador
└── secrets/                      # Claves (excluido de git)
```

### 7.1 Qué pasa con el código actual (v1)
- **Se reutiliza:** códec GSM-7, enrutador uSMS, cifrado de tramas y anti-repetición, `HubServer`, `P2PClient`, base de datos y sincronización por secuencia, SOS, `EngineHolder` + servicio 24/7 + `BootReceiver`, `SmsSender` con confirmación real, emparejamiento por QR, pantalla del kiosco y `KioskController`/`KioskAdminReceiver` (base de FamilyMesh Kids).
- **Se simplifica:** el árbitro entre varios móviles con SIM pasa a ser una cola de SMS con resumen (solo el Hub envía). El directorio deja de fusionarse por CRDT y pasa a órdenes al Hub.
- **Se elimina:** `ai_orchestrator/` (Mesa Redonda con IA), aprovisionamiento por Bluetooth (OBEX/AT), J2ME, WebRTC, envío y reenvío de SMS desde móviles de padres.
- **Se congela:** portal micro-web KaiOS (se mantiene el código, sin desarrollo nuevo).

---

## 8. HOJA DE RUTA

### FASE 1: Validación con hardware real (antes de programar más)
Con un Android con SIM (Hub), un móvil de padre, un Nokia y **2-3 Android viejos de marcas distintas** (para Kids):
- ¿Cuál es el límite real de SMS automáticos? ¿Cambia si el Hub es la app de SMS predeterminada?
- ¿Se puede leer el número de la propia SIM (`SubscriptionManager.getPhoneNumber`) con el operador usado?
- ¿Sobrevive el servicio 24 h con pantalla apagada en esa marca?
- ¿Llega bien el formato `[Casa] Mama: ...` y el Nokia responde al contexto correcto?
- **Kids:** ¿funciona el QR de fábrica (6 toques) en cada marca? ¿Qué restricciones de Device Owner respeta cada fabricante? ¿Se puede llamar, recibir llamadas filtradas y cambiar a SMS sin datos?

Resultado: tabla de hallazgos añadida a la sección 9 de este plan.

### FASE 2: Tres apps y puesta en marcha
- Flavors `hub`, `family` y `kids` con manifiestos separados (SMS en Hub y Kids; Device Owner solo en Kids).
- Hub como app de SMS predeterminada (receptor `SMS_DELIVER`, servicio de respuesta rápida y actividad de redacción mínimas).
- Asistente del Hub con casillas por marca de móvil.
- Alta del padre con verificación por SMS. Alta del Nokia por SMS de bienvenida + "OK".
- **FamilyMesh Kids:** QR de aprovisionamiento desde la app del padre, alta con código de invitación, launcher fijo, restricciones de Device Owner, lista blanca de llamadas, cambio automático a SMS, liberar móvil.
- Reorganizar `lib/` según la sección 7 y eliminar lo marcado como "se elimina".

### FASE 3: Capa de SMS
- Resumen por ventana, presupuesto, horas de silencio, grupos por niño, ritmo de envío.
- Comandos `AYUDA`, `GRUPOS`, `SOS`.

### FASE 4: Relé y avisos push
- Servidor `relay/` en Dart: registro de familias por hash de la clave, reenvío de tramas cifradas, cola para dispositivos desconectados, avisos APNs y FCM sin contenido, alerta de Hub desconectado.
- Enlace saliente permanente desde el Hub; los clientes prueban Wi-Fi local y si no, el relé.
- Despliegue en el servidor del publicador con HTTPS.

### FASE 5: Salud, restauración y publicación
- Vigilancia de salud y alertas (incluida temperatura de batería).
- Restaurar Hub desde el móvil de un padre.
- Piloto en tres escalones: casa del publicador → 3-5 familias conocidas (prueba cerrada de Play) → público. Medir: ¿lo montó la familia sola?, ¿el Hub aguantó 30 días?, SMS gastados al mes.
- Publicación de FamilyMesh (App Store y Google Play) y FamilyMesh Hub (Google Play); APK de Kids en el servidor del publicador con actualizaciones silenciosas.

---

## 9. ESTADO Y HALLAZGOS
- **v1 (commit `5b048e9`):** 89 tests en verde, `flutter analyze` sin avisos, APK e iOS compilan. Nada probado aún en hardware real.
- **Fase 1:** pendiente.
