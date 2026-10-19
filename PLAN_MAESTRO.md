# PROYECTO: "FamilyMesh" — Plataforma de Chat Familiar P2P entre Smartphones y Dumbphones

## 0. INSTRUCCIONES DIRECTAS PARA EL AGENTE DE ANTIGRAVITY
El usuario NO programa. Tú (el Agente de IA del IDE) eres el Arquitecto de Software y Desarrollador Principal.
1. **Autonomía total:** Ejecuta comandos de terminal, crea la estructura de archivos, instala paquetes, configura permisos en `AndroidManifest.xml` e `Info.plist`, escribe el código completo (sin placeholders tipo `// TODO`) y verifica que compile sin errores.
2. **Desarrollo iterativo:** Avanza **Fase por Fase**. Al terminar cada Sub-fase, ejecuta `flutter analyze` y las pruebas necesarias para confirmar que no hay errores antes de pedir confirmación al usuario para pasar a la siguiente.
3. **Idioma de la Interfaz:** Toda la interfaz de usuario (UI) de la app debe estar en **Español**.

---

## 1. VISIÓN ARQUITECTÓNICA DEL SISTEMA
Aplicación móvil unificada en **Flutter** (compatible con iOS y Android) con módulos nativos en **Kotlin (Android)** para control de hardware de bajo nivel (SMS, Bluetooth Classic OBEX/SPP/AT y servicios en segundo plano 24/7).

### Roles de Dispositivo (Seleccionables o auto-asignados en la misma App):
1. **Nodo Central de Casa ("Home Hub" - Android Antiguo reciclado):**
   - Funciona 24/7 enchufado en casa (con Wi-Fi, con o sin SIM).
   - Actúa como coordinador P2P, base de datos maestra (CRDT), cola de mensajes offline y servidor de IA/configuración Bluetooth.
2. **Nodo Padre/Tutor (Smartphone Android o iOS de uso diario):**
   - Interfaz moderna tipo WhatsApp para chats individuales y grupales.
   - Si es **Android con SIM**, actúa además como **Pasarela SMS (SMS Gateway)** en segundo plano para enviar/recibir mensajes hacia los *dumbphones* de los hijos.
   - Si es **iOS**, se comunica por red P2P con el Home Hub o con un Android Padre para que estos disparen los SMS en su nombre.
3. **Dispositivo Hijo (Dumbphone / Nokia antiguo / Feature Phone / Android en Modo Kiosco):**
   - **Nivel 1 (Básico Puro - Solo SMS):** Interactúa mediante SMS nativos con enrutamiento contextual inteligente y agenda `.vcf` inyectada por Bluetooth.
   - **Nivel 2 (Java J2ME):** Recibe por Bluetooth un applet `.jar` ligero que escucha SMS en el puerto binario `50000` (WMA API). El envío de SMS binario a ese puerto ya existe (`sendDataSms`); el applet `.jar` está pendiente (ver sección 7).
   - **Nivel 3 (Micro-Web / KaiOS):** Accede a un portal HTML ultraligero servido localmente o vía túnel por el Home Hub.
   - **Nivel 4 (Android Reciclado - Modo Kiosco):** La misma app Flutter configurada como *Home Launcher* bloqueado (solo llamadas autorizadas, chat familiar y cámara).

### Restricciones de plataforma (asumidas por diseño)
- **Google Play no admite** apps con `SEND_SMS`/`RECEIVE_SMS`/`READ_SMS` salvo que sean la app de SMS por defecto. FamilyMesh se distribuye por **APK (sideload)**.
- **iOS no puede leer ni enviar SMS** en segundo plano: los iPhone siempre dependen del Home Hub o de un Android con SIM.
- **iOS bloquea broadcast/multicast** sin el entitlement `com.apple.developer.networking.multicast` (requiere aprobación de Apple). El iPhone se empareja escaneando el QR del Hub, que ya incluye su IP.

---

## 2. ESTRUCTURA DEL REPOSITORIO A GENERAR
Cuando inicies la Fase 1, estructura el proyecto exactamente así:
```text
family_mesh/
├── android/app/src/main/kotlin/com/familymesh/family_mesh/
│   ├── EngineHolder.kt        # Motor Flutter único compartido por Activity y servicio 24/7
│   ├── NativeChannels.kt      # MethodChannel "com.familymesh/native" + EventChannel de SMS
│   ├── sms/                   # SmsReceiver, SmsSender (confirmación real por sentIntent), cola persistente
│   ├── bluetooth/             # SDP (ACTION_UUID), cliente OBEX troceado, comandos AT (siempre en hilo de fondo)
│   ├── service/               # HubForegroundService (specialUse) + BootReceiver (rearranque tras reinicio)
│   └── kiosk/                 # KioskController (launcher HOME + lock task) + KioskAdminReceiver (Device Owner)
├── ios/                       # Permisos de red local, Bonjour, Bluetooth y cámara (Info.plist); iOS mínimo 15.0
├── assets/
│   ├── device_profiles.json   # Diccionario local de configuraciones para Nokias/Dumbphones conocidos
│   └── j2me/                  # Payload precompilado .jar para Nokias Serie 40 (pendiente)
├── lib/
│   ├── core/
│   │   ├── database/          # SQLite (sqflite) con fusión CRDT LWW por HLC, cursor de sincronización y cola SMS
│   │   ├── native_bridge/     # Puente Dart <-> Kotlin
│   │   ├── p2p_network/       # HubServer, P2PClient, árbitro SMS, descubrimiento por baliza UDP
│   │   ├── protocol/          # Códec uSMS (GSM-7) y enrutador contextual
│   │   ├── security/          # PIN PBKDF2, HMAC, cifrado de tramas AES-256-GCM, anti-repetición
│   │   └── runtime/           # FamilyRuntime (núcleo sin UI) + identidad y emparejamiento por QR
│   ├── ai_orchestrator/
│   │   ├── agent_service.dart # Bucle de herramientas común a Gemini / OpenAI / Claude / Groq + motor local
│   │   ├── bt_tools.dart      # Function Calling / Tools para que la IA controle el Bluetooth
│   │   └── media_translator.dart # Traductor de Fotos/Audios a texto para SMS (requiere consentimiento)
│   ├── features/
│   │   ├── onboarding_roundtable/ # Asistente "Mesa Redonda"
│   │   ├── pairing/           # Emparejamiento de móviles escaneando el QR del Hub
│   │   ├── parent_chat/       # Chats y lista blanca para padres (envía por el Hub)
│   │   ├── home_hub/          # Pantalla negra OLED + QR de emparejamiento + enlaces del portal web
│   │   └── child_kiosk/       # Launcher bloqueado para hijos con Android reciclado
│   └── main.dart              # Inicializa FamilyRuntime ANTES de runApp
└── pubspec.yaml
```

---

## 3. HOJA DE RUTA DE EJECUCIÓN PASO A PASO (ROADMAP PARA EL AGENTE)

### FASE 1: Cimientos, Base de Datos Local y Puente Nativo Android (SMS + Background)

Objetivo: Crear el proyecto Flutter, la base de datos de mensajes y grupales, y el canal nativo en Kotlin para que un móvil Android pueda leer y enviar SMS automáticamente en segundo plano sin intervención humana.

⚬ Paso 1.1: Inicializar proyecto Flutter (flutter create family_mesh) e instalar dependencias base (sqflite o drift, provider o riverpod, permission_handler, shared_preferences, uuid, qr_flutter, mobile_scanner).
⚬ Paso 1.2: Programar la capa de Base de Datos (lib/core/database/):
  ⚬ Tablas: Nodes (dispositivos de la familia, rol, modelo, capacidades, teléfono), Groups (id, nombre, lista de miembros), Messages (id, group_id, sender_id, texto, adjunto_path, timestamp_hlc, estado_envio), SmsContextWindow (registro del último grupo que escribió a cada niño para respuestas sin código).
⚬ Paso 1.3: Programar el Módulo Nativo Android en Kotlin (MethodChannel: "com.familymesh/native"):
  ⚬ Configurar permisos en AndroidManifest.xml: SEND_SMS, RECEIVE_SMS, READ_SMS, FOREGROUND_SERVICE, FOREGROUND_SERVICE_SPECIAL_USE, RECEIVE_BOOT_COMPLETED, WAKE_LOCK, REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, POST_NOTIFICATIONS y BLUETOOTH_SCAN/CONNECT (ACCESS_FINE_LOCATION solo hasta Android 11, `maxSdkVersion=30`).
  ⚬ Implementar SmsReceiver.kt (BroadcastReceiver para android.provider.Telephony.SMS_RECEIVED) que envíe cada SMS a Flutter por un EventChannel. **Si no hay nadie escuchando en Dart, el SMS se guarda en una cola persistente** que Flutter vacía al arrancar (`drainPendingSms`). No registrar el contenido de los SMS en el log.
  ⚬ Implementar sendSms(phoneNumber, messageText) con SmsManager y divideMessage, **esperando el `sentIntent` de cada parte**: éxito solo si salieron todas; fallo "seguro" si no salió ninguna; resultado "incierto" (no reintentar) si salió solo una parte o el módem no confirma en 60 s.
  ⚬ Implementar HubForegroundService.kt (tipo **`specialUse`**: `dataSync` está limitado a 6 h/día desde Android 15) con WifiLock / PartialWakeLock. **El servicio debe mantener vivo el motor Flutter** (`EngineHolder`, compartido con la Activity): si el código Dart vive solo en la Activity, al cerrarla el Hub deja de funcionar aunque el servicio siga activo.
  ⚬ Implementar BootReceiver.kt para rearrancar el Hub tras un reinicio o apagón si el modo Hub estaba activado.
  ⚬ El núcleo de la app (`FamilyRuntime`) se inicializa en `main()` antes de `runApp`, sin depender de ningún widget, para que funcione también cuando el servicio arranca el motor sin pantalla.

### FASE 2: El Motor de Protocolo "uSMS" (Enrutamiento Inteligente para Nokias)

Objetivo: Lograr que un teléfono básico que solo envía y recibe SMS normales pueda participar en múltiples grupos y chats privados sin escribir comandos complejos.

⚬ Paso 2.1: Crear lib/core/protocol/usms_codec.dart:
  ⚬ Sanitizador GSM-7: traduce emojis comunes (❤️ -> <3, 👍 -> (OK), también con tono de piel) y **conserva los caracteres que sí pertenecen al alfabeto GSM-7** (ñ, Ñ, ¿, ¡, é, ü, à...). Solo se sustituyen los que no existen en GSM-7 (á, í, ó, ú, ç...) para no saltar a UCS-2 (70 caracteres).
  ⚬ Contador de segmentos en **septetos**: los caracteres de la tabla de extensión (`[ ] { } ~ ^ | \ €`) ocupan 2.
  ⚬ Formateador Saliente (Hacia el Nokia): Añade prefijo corto del grupo y remitente. Ejemplo: [Casa] Mama: ¿A que hora llegas?.
⚬ Paso 2.2: Crear el Enrutador Contextual Entrante (Desde el Nokia):
  ⚬ Cuando entra un SMS desde el número de un Hijo:
    1. Filtro de Lista Blanca (Cortafuegos): Verificar que el número remitente pertenece a un miembro registrado en Nodes. Si no, ignorar para el sistema de grupos.
    2. Detección de SOS: Si el cuerpo del mensaje es **SOS** (admite "sos", "S.O.S", "SOS!"), disparar alerta de emergencia a todos los padres: aviso P2P inmediato **y SMS a cada padre con número** (por si no tienen datos). **Una "S" suelta NO es SOS**: muchos niños responden "S" queriendo decir "sí".
    3. Detección de Prefijo Explícito: Si empieza por un código corto (ej. 1 , f , m , p ), enrutar al grupo o chat privado asociado a ese atajo.
    4. Ventana de Contexto Implícito (Default): Si el niño escribe solo Vale, ya salgo sin prefijos, consultar en SmsContextWindow qué grupo o padre le envió el último SMS a ese niño y enrutar la respuesta allí automáticamente.
  ⚬ El resultado del enrutador se **difunde** a toda la familia (retransmisión P2P + SMS a los demás dumbphones del grupo). Si el SMS del niño llega al Android de un padre (porque fue ese móvil quien le escribió), el padre lo **reenvía al Hub** para enrutarlo; solo se reenvían SMS de números de hijos registrados, nunca los SMS personales del padre.

### FASE 3: Red P2P Familiar (Comunicación entre Smartphones y Servidor de Casa)

Objetivo: Conectar los móviles de los padres (iOS/Android) con el "Móvil Antiguo de Casa" tanto en la misma red Wi-Fi como a través de Internet (4G/5G) sin servidores de pago.

⚬ Paso 3.1: Emparejamiento y Descubrimiento Local:
  ⚬ El Hub genera una **clave familiar aleatoria (256 bits)** y la muestra en un **QR** junto con su IP y puerto (`familymesh://pair?...`). Cada móvil se empareja una vez escaneándolo; la clave se guarda en almacenamiento seguro (Keychain/Keystore).
  ⚬ En el Wi-Fi de casa, el Hub se anuncia con una baliza UDP broadcast (puerto 53535). El paquete `multicast_dns` solo permite consultar, no anunciar, así que no hay anuncio Bonjour real.
  ⚬ Tramas WebSocket **cifradas y autenticadas con AES-256-GCM** usando la clave familiar, con protección anti-repetición (id + marca de tiempo).
  ⚬ **Ninguna trama se procesa antes de un handshake válido**, y el remitente de cada trama queda ligado al nodo autenticado en ese socket.
⚬ Paso 3.2: Conexión Remota fuera de casa:
  ⚬ ~~WebRTC DataChannels con STUN~~ **descartado**: WebRTC necesita un servidor de señalización para intercambiar offer/answer e ICE, y en redes 4G con CGNAT (lo habitual) STUN no basta y hace falta TURN. Ambos son servidores que habría que mantener.
  ⚬ **Solución adoptada:** túnel WireGuard con **Tailscale** (gratuito para uso familiar) en el Hub y en los móviles de los padres. El cliente prueba primero el Wi-Fi local y después la "dirección remota" (IP de Tailscale del Hub) configurada al emparejar. El túnel ya va cifrado.
  ⚬ **Sincronización bidireccional:** el cliente descarga lo nuevo del Hub con un **cursor de secuencia local del Hub** (no con el HLC: un mensaje creado offline con HLC antiguo se perdería) y con paginación; y sube lo que escribió sin conexión (`sync_push`). Se sincroniza también el directorio de nodos y grupos. Los cambios de estado (entregado/fallido) crean una nueva versión LWW para propagarse.
  ⚬ Reconexión automática con espera exponencial.
⚬ Paso 3.3: Árbitro de Pasarela SMS:
  ⚬ Un único nodo con SIM envía cada SMS. Confirmación en **dos fases**: el nodo debe **aceptar la orden en 5 s** (si no, failover al siguiente); una vez aceptada, **no se reasigna por tiempo** (el envío real puede tardar y reasignarlo duplicaría el SMS). Solo se reintenta en otro nodo ante un fallo explícito seguro.
  ⚬ Cada nodo se intenta **como máximo una vez** por SMS (sin bucles). Los ACK solo se aceptan del nodo asignado.
  ⚬ El Hub solo se ofrece como pasarela si de verdad tiene SIM. La cola de SMS pendientes se **persiste** en SQLite y sobrevive a reinicios.
  ⚬ El Hub **solo envía SMS a números de la familia** registrados (impide usarlo para SMS de tarificación especial).

### FASE 4: Bluetooth Nativo Avanzado + El Agente de IA ("Asistente de Mesa Redonda")

Objetivo: Que los padres pongan todos los móviles sobre la mesa y la IA configure tanto los smartphones como los Nokias antiguos por Bluetooth.

⚬ Paso 4.1: Programar el Controlador Bluetooth Classic en Kotlin (BluetoothProvisioner.kt):
  ⚬ Escaneo de dispositivos Bluetooth clásicos (BluetoothAdapter.startDiscovery()) y lectura de servicios SDP (fetchUuidsWithSdp() es **asíncrono**: esperar a `ACTION_UUID`). Todas las operaciones de socket se ejecutan **en un hilo de fondo**, nunca en el hilo principal (ANR).
  ⚬ Cliente OBEX Object Push (UUID 00001105-0000-1000-8000-00805f9b34fb): abre un socket RFCOMM hacia el Nokia y le envía un .vcf (vCard 2.1 con saltos de línea \r\n) con los contactos de los grupos y números puente. Debe **respetar el tamaño máximo de paquete** que anuncia el teléfono (PUT troceado) y **comprobar cada respuesta** (CONTINUE / SUCCESS); si no, el reintento automático de la IA nunca se activa.
  ⚬ Cliente Puerto Serie / Comandos AT (UUID 00001101-0000-1000-8000-00805f9b34fb): AT+CGMI / AT+CGMM para identificar el modelo, AT+CPBS para elegir agenda y AT+CPBW para escribir contactos. Nota: muchos Nokia exponen DUN (0x1103) en vez de SPP; es un método de último recurso.
⚬ Paso 4.2: Programar el Agente de IA Orquestador (lib/ai_orchestrator/):
  ⚬ Pantalla de ajustes para que el usuario pueda introducir opcionalmente su API Key (Google Gemini, OpenAI, Claude o Groq) o usar el motor de reglas local por defecto. La API key se guarda en **almacenamiento seguro** y se envía en cabecera, nunca en la URL. Los identificadores de modelo caducan: deben poder cambiarse en ajustes.
  ⚬ Un único bucle de herramientas para los cuatro proveedores; el resultado se construye con lo que devolvieron las herramientas (sin volver a ejecutar el motor local, que duplicaba la inyección de contactos).
  ⚬ Conectar las herramientas (Function Calling) al agente de IA:
    1. scan_bluetooth_devices()
    2. inspect_device_capabilities(mac_address)
    3. inject_contacts_via_obex_vcard(mac_address, vcard_version, encoding, contacts_list)
    4. inject_contacts_via_at_commands(mac_address, contacts_list)
    5. assign_family_roles(devices_json)
  ⚬ Si inject_contacts_via_obex_vcard devuelve un error en un Nokia viejo, la IA debe leer el error y reintentar automáticamente cambiando el formato de vCard 3.0 a vCard 2.1 o quitando caracteres especiales.
⚬ Paso 4.3: Traductor Multimedia por IA para el Chat Diario:
  ⚬ Si un padre envía una foto o nota de voz a un grupo donde hay un Hijo con Nokia Nivel 1 (solo SMS), el Home Hub pasa la imagen/audio por la IA (visión/transcripción) y envía al Nokia un SMS con la descripción: [Casa] Papa (Foto): Imagen de una pizza en la mesa del salon.
  ⚬ **Privacidad:** enviar fotos y audios de la familia a una IA en la nube requiere un **consentimiento explícito** en ajustes (desactivado por defecto; sin él se usa solo el pie de foto).

### FASE 5: Las 4 Interfaces de Usuario (Padres, Home Hub, Kiosco Infantil y Portal Micro-Web)

Objetivo: Construir las pantallas limpias e intuitivas para cada miembro de la familia.

⚬ Paso 5.1: El Asistente de "Mesa Redonda" (onboarding_roundtable):
  ⚬ Paso a paso guiado con un solo botón central: "Pon todos los móviles encima de la mesa y pulsa Configurar Familia".
  ⚬ Detector automático del caso "Familia 100% iPhone": si detecta que los padres usan iOS y el Home Hub no tiene SIM, muestra el aviso guiado recomendando insertar una SIM en el Home Hub Android o activar el Atajo de iOS.
⚬ Paso 5.2: Interfaz de Padres (parent_chat):
  ⚬ Lista de chats individuales y grupos familiares.
  ⚬ Indicador visual al lado del nombre de cada hijo: 🟢 Conectado por Wi-Fi, 🔵 Modo SMS (Nokia), 🔴 SOS.
  ⚬ Gestor visual de Permisos/Lista Blanca: interruptor para autorizar qué números de teléfono (abuelos, tíos) pueden escribir al hijo. Los cambios se envían al Hub (`directory_update`, solo aceptado de padres aprobados).
  ⚬ Los mensajes de los padres se envían **a través del Hub** (o quedan pendientes y se suben al reconectar), nunca solo a la base de datos local.
⚬ Paso 5.3: Interfaz "Servidor de Casa" (home_hub):
  ⚬ Fondo 100% negro (#000000) para no quemar ni gastar pantalla en el móvil viejo enchufado.
  ⚬ Indicadores de salud en verde: Wi-Fi activo, SIM activa (si tiene), Nodos conectados, cola de SMS procesados y Código QR para emparejar nuevos móviles de padres (contiene la clave familiar: no compartirlo fuera de casa). Lista de enlaces personales del portal micro-web.
⚬ Paso 5.4: Experiencias adicionales para el Niño:
  ⚬ Modo Kiosco Android (child_kiosk): Pantalla de inicio minimalista bloqueada por PIN parental con solo 3 botones grandes: Chat Familiar, Llamar a Familia y Cámara. Conmuta sola entre Wi-Fi (conectado al Hub) y SMS (en la calle sin datos; el SMS lleva el atajo del grupo como prefijo para que el enrutador lo coloque bien).
  ⚬ **Sin PIN por defecto:** la primera vez los padres eligen uno. El bloqueo real requiere activar la app como launcher (HOME) y Lock Task; para un bloqueo total, configurar la app como **Device Owner** una vez: `adb shell dpm set-device-owner com.familymesh.family_mesh/.kiosk.KioskAdminReceiver`.
  ⚬ Servidor Micro-Web Local (Para Feature Phones con navegador / KaiOS): El Home Hub levanta un micro-servidor HTTP que sirve HTML 2.0 de texto con enlaces numéricos (accesskey="1"). **Cada teléfono tiene un enlace personal** (`/?n=<nodo>&k=<token>`, token derivado de la clave familiar) que se guarda como marcador; el remitente es siempre ese nodo y solo puede escribir en sus grupos. Sin enlace válido: 401.

---

### FASE 6: Endurecimiento, Seguridad y Protección Criptográfica

Objetivo: Blindar la red familiar frente a ataques de fuerza bruta, accesos no autorizados, inyecciones de código (XSS), adulteración de mensajes en tránsito y extracción de datos locales.

⚬ Paso 6.1: Servicio Criptográfico Central (`lib/core/security/`):
  ⚬ PIN parental con **PBKDF2-HMAC-SHA256 y salt aleatorio** por dispositivo (un SHA-256 con salt fijo se rompe al instante: un PIN de 4 dígitos son 10.000 combinaciones). La verificación se hace fuera del hilo de la interfaz.
  ⚬ Comparación de credenciales en tiempo constante (`fixedTimeEquals`).
  ⚬ **Cifrado autenticado AES-256-GCM** de todas las tramas P2P con la clave familiar (`FrameCipher`) y protección anti-repetición (`ReplayGuard`). Las firmas HMAC (`P2PEnvelope.signed`) quedan como utilidad.
  ⚬ Sanitización HTML (`sanitizeHtml`) y limpieza de caracteres de control con truncado (`sanitizeAndTruncateText`).
⚬ Paso 6.2: Defensa Anti-Fuerza Bruta en Modo Kiosco: bloqueo de 30 s tras 3 intentos y 60 s tras 5, **persistido** (cerrar y reabrir la app no lo reinicia), con banner y cuenta atrás.
⚬ Paso 6.3: Micro-Web Portal: límite de 16 KB en `POST /send` (413), escape de HTML y **enlace personal con token por nodo**.
⚬ Paso 6.4: Cortafuegos P2P (`hub_server.dart`): solo entran nodos aprobados o emparejados con la clave familiar; los bloqueados reciben `UNAUTHORIZED_NODE` y cierre `policyViolation`. Nada se procesa antes del handshake; el remitente se liga al socket.
⚬ Paso 6.5: Almacenamiento: `android:allowBackup="false"` y `fullBackupContent="false"`; clave familiar y API key en Keychain/Keystore.

---

## 7. ESTADO TRAS LA REVISIÓN (2026-10-19) Y PENDIENTES CONOCIDOS

Implementado y cubierto por tests (89 tests, `flutter analyze` sin avisos, el APK de Android y la app de iOS compilan):
- Todas las correcciones descritas arriba en las Fases 1, 2, 3, 5 y 6.
- Fase 4: bucle de herramientas para los cuatro proveedores, Bluetooth robusto y consentimiento para multimedia.

Pendiente o sin verificar en hardware real:
1. **Probar en dispositivos reales**: confirmación `sentIntent` con SIM, rearranque tras reinicio, OBEX con un Nokia real y kiosco como Device Owner. Los tests simulan el hardware.
2. **Adjuntos**: las fotos/audios no se sincronizan entre móviles; el traductor multimedia aún no se invoca automáticamente en el Hub al despachar a un Nokia.
3. **Applet J2ME (Nivel 2)**: falta el `.jar`; el envío de SMS binario al puerto 50000 ya está.
4. **Acceso remoto**: requiere instalar Tailscale en el Hub y en los móviles de los padres e introducir la IP 100.x del Hub al emparejar.
5. **iOS**: sin entitlement de multicast, el iPhone se conecta por la IP del QR. Si la IP del Hub cambia por DHCP, hay que reservarla en el router o volver a escanear.
6. **Modelos de IA**: los identificadores por defecto (`gemini-3.5-flash`, `gpt-5.4-mini`, `claude-opus-5-5`, `openai/gpt-oss-20b`) deben revisarse periódicamente.
7. La conversación abierta en la pantalla de padres no se refresca sola al llegar mensajes nuevos (sí al reabrirla).
8. La base de datos SQLite no está cifrada en reposo (mitigado con `allowBackup=false`).
