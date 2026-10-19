# 📱 FamilyMesh — Plataforma de Chat Familiar P2P Híbrida (Smartphones & Dumbphones)

**FamilyMesh** es una solución integral y soberana de comunicación familiar desarrollada en **Flutter** con extensiones nativas en **Kotlin (Android)**. Permite conectar sin intermediarios ni costes de servidores en la nube los teléfonos inteligentes modernos de los padres (iOS / Android) con teléfonos básicos (*dumbphones* / Nokias con teclado físico / KaiOS) y dispositivos Android reciclados para los hijos.

---

## 🏗️ 1. Arquitectura del Sistema

```mermaid
graph TD
    subgraph "HOGAR (Red Wi-Fi Local)"
        HUB["🏠 Home Hub (Android Reciclado 24/7)<br/>• SQLite + CRDT (Relojes HLC)<br/>• Servidor WebSocket (:8799)<br/>• Servidor Micro-Web (:8080)<br/>• Pasarela SMS (SIM activa)<br/>• Orquestador IA & Bluetooth"]
        PARENT_WIFI["📱 Padre / Madre (Wi-Fi)<br/>WebSocket P2P Cifrado"]
        KIOSK_WIFI["🧸 Hijo Android Kiosco (Wi-Fi)<br/>WebSocket P2P + PIN Lockout"]
        KAIOS_WIFI["📟 Dumbphone KaiOS (Wi-Fi)<br/>Portal Micro-Web HTML 2.0"]
        
        PARENT_WIFI <==>|WebSocket Local| HUB
        KIOSK_WIFI <==>|WebSocket Local| HUB
        KAIOS_WIFI <==>|HTTP Local| HUB
    end

    subgraph "EXTERIOR (Calle / 4G / 5G / Cobertura Móvil)"
        PARENT_4G["📱 Padre / Madre (En Movilidad)<br/>WebRTC DataChannels (STUN)"]
        NOKIA_SMS["📟 Hijo (Nokia 3310 / Básico)<br/>SMS Puro (uSMS Protocol)"]
        KIOSK_4G["🧸 Hijo Kiosco (Sin Datos)<br/>Conmutación Automática a SMS"]
    end

    PARENT_4G <==>|WebRTC P2P (stun.l.google.com)| HUB
    HUB <==>|Envío/Recepción SMS Físicos| NOKIA_SMS
    HUB <==>|SMS de Emergencia / Respaldo| KIOSK_4G
```

---

## 👥 2. Roles de Dispositivo y Modos de Operación

### 1. 🏠 Servidor Central de Casa (*Home Hub*)
* **Propósito:** Teléfono Android antiguo permanentemente conectado a la corriente y al Wi-Fi de casa.
* **Interfaz OLED-Saver:** Pantalla 100% negra (`#000000`) de consumo cero para evitar quemados de pantalla, con métricas en verde fósforo y código QR para emparejamiento.
* **Servicio 24/7:** `HubForegroundService` nativo con `WakeLock` y `WifiLock` para evitar que el sistema operativo duerma el proceso.
* **Base de Datos Distribuida:** Motor SQLite con replicación libre de conflictos (**CRDT**) mediante **Relojes Lógicos Híbridos (HLC)**.
* **Árbitro de Pasarela SMS:** Si hay varios dispositivos Android con SIM en el hogar, el Hub arbitra el despacho para evitar envíos SMS duplicados con tolerancia a fallos (failover en 5s).

### 2. 📱 Nodo Padre / Tutor (*Smartphone iOS o Android*)
* **Mensajería Familiar:** Interfaz moderna estilo WhatsApp con chats individuales y grupales.
* **Monitor de Estado:** Estados de presencia en tiempo real por cada hijo:
  - 🟢 **En Línea (Wi-Fi):** Mensajería instantánea directa P2P de latencia cero.
  - 🔵 **Modo SMS (Nokia):** Enrutamiento automático hacia la pasarela SMS.
  - 🔴 **Alerta SOS:** Indicador prioritario de llamada de auxilio.
* **Lista Blanca / Cortafuegos:** Control parental para autorizar qué números (abuelos, familiares) pueden comunicarse con el menor.

### 3. 🧸 Modo Kiosco Infantil (*Android Reciclado*)
* **Interfaz Minimalista y Protegida:** Solo 3 accesos rápidos principales (Chat Familiar, Llamada a Padres y Cámara).
* **Conmutación Inteligente:** Detecta pérdida de Wi-Fi y conmuta automáticamente el canal a SMS sin interrumpir la experiencia.
* **Botón de Pánico SOS:** Envío de ubicación y mensaje de emergencia prioritario a todos los tutores con un solo toque.
* **Protección contra Fuga y Fuerza Bruta:** Salida bloqueada por PIN parental con defensa criptográfica activa.

### 4. 📟 Dispositivos Básicos (*Nokias, Feature Phones y KaiOS*)
* **Nivel 1 (SMS Puro - uSMS):** Sanitización GSM-7 (160 caracteres, emojis a ASCII), prefijos contextuales automáticos (`[Familia] Mamá: Hola`) y enrutamiento inteligente sin que el niño deba escribir comandos.
* **Nivel 2 (Micro-Web KaiOS):** Servidor HTTP local con páginas ultraligeras de alto contraste y atajos numéricos (`accesskey="1"`) para chatear sin coste de SMS en casa.

---

## 🔒 3. Endurecimiento, Criptografía y Seguridad

FamilyMesh incorpora múltiples capas de defensa en profundidad para proteger la privacidad de los menores y la integridad de la red:

| Vector de Amenaza | Mecanismo de Defensa Implementado | Ubicación en Código |
| :--- | :--- | :--- |
| **Ataques de Fuerza Bruta (PIN)** | Bloqueo temporal progresivo (3 fallos = 30s, 5 fallos = 60s) con banner y cuenta regresiva. | `child_kiosk_screen.dart` |
| **Ataques de Canal Lateral (Timing)** | Comparación de credenciales en tiempo constante (`fixedTimeEquals`) mediante XOR de bytes. | `security_service.dart` |
| **Compromiso de Credenciales** | Almacenamiento y validación de PIN mediante **SHA-256** con *Salt* determinista. | `security_service.dart` |
| **Adulteración de Mensajes P2P** | Firmas digitales **HMAC-SHA256** en sobres `P2PEnvelope` para autenticación e integridad. | `security_service.dart` & `network_models.dart` |
| **Intrusión en Red Local** | Rechazo en *Handshake* WebSocket a nodos no autorizados (`isApproved == false`) con código `policyViolation`. | `hub_server.dart` |
| **Inyecciones Cross-Site Scripting (XSS)** | Sanitización y escape completo de entidades HTML (`sanitizeHtml`) en el portal Micro-Web. | `security_service.dart` & `hub_server.dart` |
| **Agotamiento de Memoria (DoS)** | Límite estricto de **16 KB** en peticiones POST HTTP rechazando con `413 Payload Too Large`. | `hub_server.dart` |
| **Extracción Física / ADB** | Desactivación de copias de seguridad en depuración USB (`allowBackup="false"`, `fullBackupContent="false"`). | `AndroidManifest.xml` |

---

## 🤖 4. Orquestador de Inteligencia Artificial y Bluetooth

* **Asistente de "Mesa Redonda":** Puesta en marcha con un solo botón central (*"Pon los móviles en la mesa y pulsa Configurar"*).
* **Aprovisionamiento Zero-Touch vía Bluetooth Clásico:**
  - Envío automático de agendas telefónicas en formato **vCard 2.1** mediante **OBEX Object Push**.
  - Identificación de modelos antiguos y configuración directa mediante comandos **AT** por puerto serie RFCOMM.
* **Traductor Multimedia Familiar:**
  - Transcripción de mensajes de voz y descripción de imágenes por visión computacional (Google Gemini / Local).
  - Conversión a texto descriptivo conciso enviado por SMS al Nokia del niño: `"[Casa] Papá (Foto): Una pizza en la mesa del salón"`.

---

## 📂 5. Estructura del Código Fuente

```text
family_mesh/
├── android/app/src/main/
│   ├── AndroidManifest.xml        # Permisos críticos (SMS, BT, WakeLock) y directivas de seguridad
│   └── kotlin/.../
│       ├── sms/                   # SmsReceiver (BroadcastReceiver) + SmsManager saliente
│       ├── bluetooth/             # BluetoothProvisioner (OBEX Object Push + Comandos AT)
│       └── service/               # HubForegroundService 24/7 con WakeLocks
├── lib/
│   ├── core/
│   │   ├── database/              # SQLite, Relojes Lógicos Híbridos (HLC) y modelos relacionales
│   │   ├── native_bridge/         # MethodChannel y EventChannel hacia Kotlin
│   │   ├── p2p_network/           # HubServer, P2PClient, mDNS Discovery, WebRTC STUN y Envelopes
│   │   ├── protocol/              # Motor uSMS (Codec GSM-7, enrutamiento contextual y SOS)
│   │   └── security/              # Servicio Criptográfico (SHA-256, HMAC, XSS, Lockout)
│   ├── ai_orchestrator/           # Conector LLM Gemini, Tools de Bluetooth y traductor multimedia
│   └── features/
│       ├── home_hub/              # Pantalla OLED del Servidor de Casa
│       ├── parent_chat/           # Pantalla de Chat Familiar y Lista Blanca
│       ├── child_kiosk/           # Launcher infantil bloqueado por PIN
│       └── onboarding_roundtable/ # Asistente de configuración guiada
└── test/                          # Suite integral de pruebas unitarias, de integración y de widgets
```

---

## 🚀 6. Guía de Ejecución y Validación

### Prerrequisitos
- **Flutter SDK:** >= 3.6.0 (Canal Stable)
- **Dart SDK:** >= 3.6.0
- **Android SDK:** API 21 a 34 (Java 17)

### Comandos de Verificación de Calidad

1. **Instalar dependencias:**
   ```bash
   cd family_mesh
   flutter pub get
   ```

2. **Ejecutar análisis estático (0 lints, 0 errores garantizados):**
   ```bash
   flutter analyze
   ```

3. **Ejecutar la suite completa de pruebas (60/60 pruebas pasando):**
   ```bash
   flutter test
   ```

4. **Ejecutar pruebas específicas de Seguridad y Hardening:**
   ```bash
   flutter test test/security_hardening_test.dart
   flutter test test/kiosk_security_widget_test.dart
   ```

5. **Lanzar la aplicación:**
   ```bash
   flutter run
   ```

---

## 📜 Licencia y Filosofía
Proyecto desarrollado con fines de soberanía digital familiar, privacidad infantil y reciclaje de hardware existente sin suscripciones ni dependencias de plataformas privativas de mensajería comercial.
