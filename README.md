# Etxekoak

> Antes llamado FamilyMesh. Los textos visibles ya dicen Etxekoak; los identificadores internos (`com.familymesh.*`, el esquema de enlace `familymesh://` y el directorio `family_mesh/`) conservan el nombre antiguo a propósito y se cambiarán al separar las tres apps (Fase 2).

**La forma fácil de que tus hijos hablen con su familia, sin darles un smartphone.**

Etxekoak une en un solo chat familiar a los adultos (iPhone o Android), a los hijos con un móvil básico tipo Nokia (por SMS), a los hijos con un Android antiguo convertido en móvil protegido y a los abuelos sin app. Es gratis, sin anuncios, y reutiliza aparatos que la familia ya tiene.

> **Estado (diciembre de 2026):** el diseño completo está en [`PLAN_MAESTRO.md`](PLAN_MAESTRO.md) (v2). El código actual es el **prototipo v1** (una sola app con todos los roles), sin el módulo de IA, con 78 tests en verde y `flutter analyze` limpio, pero **aún no se ha probado en teléfonos reales** ni reorganizado según el plan v2. El siguiente paso es la Fase 1: validación con hardware real.

---

## Cómo funciona

```
              ┌──────── Conexión fuera de casa (cifrada de extremo a extremo) ────────┐
              └──────▲──────────────────────────────────────────────▲────────────────┘
                     │                                               │
 📱 Etxekoak ────────┤                                               │
 (adultos)           └────── Wi-Fi de casa ──────► 🏠 La Base (Android viejo con SIM, enchufado en casa)
 🧒 Móvil protegido                                    guarda todo y hace de cartero de la familia
 (Android del hijo)                                                │ SMS
                                                             📟 Nokia del hijo · 👵 abuelos sin app
```

- **La Base** es un móvil Android antiguo con SIM que se queda enchufado en casa. Es la única fuente de verdad de la familia y la que envía los SMS a los Nokia.
- Un **Nokia** no necesita app: el niño recibe los mensajes como SMS (`[Casa] Mamá: ¿a qué hora llegas?`) y responde normalmente; Etxekoak coloca cada respuesta en el chat correcto.
- El **móvil protegido** es un Android antiguo bloqueado para que el niño solo pueda hablar con su familia: chat, llamadas a contactos aprobados, SOS y cámara.
- Todo el tráfico va **cifrado con la clave de la familia**. Fuera de casa pasa por un servidor que solo reenvía mensajes que no puede leer.
- **La excepción, dicha claro:** el último tramo hasta un Nokia o un familiar sin app va por SMS, y ahí La Base convierte el mensaje a texto. La app **marcará** en cada chat quién lo recibe por SMS; todavía no está implementado (ver el [principio 7 del plan](PLAN_MAESTRO.md)).

## Las tres apps

| App | Para quién | Dónde se consigue |
|---|---|---|
| **Etxekoak** | Adultos | App Store, Google Play y F-Droid |
| **Etxekoak Hub** ("La Base") | El móvil viejo que se queda en casa | Se instala sola al escanear un código con el móvil recién restablecido (alternativa: Google Play) |
| **Etxekoak Kids** | El Android del hijo | Se instala sola al escanear un código con el móvil recién restablecido |

La app de los padres se publicará también en F-Droid. Hoy no puede: su lector de QR usa Google ML Kit, que F-Droid no acepta, y habrá que sustituirlo por un lector libre (anotado en el plan, sección 2.1).

## Lo único que hace la familia

Todo se configura desde la app de un adulto, que dice qué aparatos y qué tarifas hacen falta y guía cada paso. A la familia solo le quedan los gestos físicos:

1. Conseguir los aparatos y las tarjetas SIM que indica la app.
2. Meter las SIM, cargar y enchufar.
3. Restablecer de fábrica La Base y el Android del hijo, tocar 6 veces la pantalla de bienvenida y escanear el código.
4. Hacer una foto a la pegatina del router.
5. En el Nokia: marcar `*#06#` para la foto, y que el niño responda "OK".

Todo lo demás (comprobar que cada aparato sirve, instalar, dar permisos, ajustes, grupos, actualizaciones y diagnóstico de problemas) lo hace Etxekoak.

---

## Qué hay construido (prototipo v1)

| Área | Estado |
|---|---|
| Base de datos local con sincronización por secuencia en los dos sentidos | ✅ Implementado y probado |
| Protocolo SMS para Nokia: GSM-7, prefijos de grupo, respuesta por contexto, SOS | ✅ Implementado y probado |
| Servidor de La Base y cliente: handshake obligatorio, tramas cifradas AES-256-GCM, anti-repetición | ✅ Implementado y probado |
| Cola de SMS con confirmación real del módem y cola persistente | ✅ Implementado y probado |
| Servicio 24/7 en Android, arranque tras reinicio, SMS recibidos con la app cerrada | ✅ Implementado (sin probar en hardware) |
| Emparejamiento por QR | ✅ Implementado (versión v1: el móvil del adulto escanea a La Base) |
| Modo kiosco: launcher, PIN con PBKDF2, bloqueo por intentos | ✅ Implementado (sin aprovisionamiento por QR de fábrica) |
| Asistente de IA (Mesa Redonda) | 🗑️ Eliminado: las fotos y audios llegan a los Nokia como SMS con su pie de foto, sin servicios externos |
| Tres apps separadas, alta guiada, La Base y Kids como dueñas del dispositivo, relé con avisos push, recomendador de tarifas | 📝 Diseñado en el plan v2, **pendiente** |

## Estructura actual del repositorio

```text
TheThingChatApp/
├── PLAN_MAESTRO.md          # Plan v2: diseño, decisiones y hoja de ruta (documento principal)
├── CONTRIBUTING.md          # Cómo compilar y contribuir (español e inglés)
├── LICENSE                  # AGPL-3.0
├── family_mesh/             # App Flutter (prototipo v1)
│   ├── lib/core/            # Base de datos, protocolo SMS, red, seguridad, runtime
│   ├── lib/features/        # Pantallas: chat de adultos, La Base, kiosco, emparejamiento
│   ├── android/             # Kotlin: SMS, servicio 24/7, kiosco, Bluetooth
│   └── test/                # 78 tests
├── tools/publisher/         # Asistente de configuración del publicador (Apple, avisos, relé)
└── secrets/                 # Claves del publicador (excluido de git)
```

La estructura objetivo (tres flavors, `relay/`, `tools/tariffs/`) está en la sección 7 del plan.

---

## Desarrollo

**Requisitos:** Flutter 3.44 (Dart 3.12), Java 17 para Android, Xcode con iOS 15 como mínimo.

```bash
cd family_mesh
flutter pub get
flutter analyze      # sin avisos
flutter test         # 78 tests
flutter run
```

**Configuración del publicador** (una sola vez: clave de avisos de Apple, distribuidor de avisos sin Google y configuración del relé):

```bash
tools/publisher/setup.sh           # guiado
tools/publisher/setup.sh --check   # solo comprueba
```

---

## Principios

- **Gratis para las familias:** sin anuncios, sin pagos dentro de la app, sin analítica de terceros ni enlaces de afiliado.
- **Privacidad:** los mensajes viven en La Base de cada casa y viajan cifrados de extremo a extremo, salvo el tramo final por SMS hasta un Nokia, que la app señalará en cada chat (pendiente).
- **Software libre (AGPL-3.0):** cualquiera puede usarlo, estudiarlo, mejorarlo y montar su propio servidor; quien lo ofrezca como servicio comparte sus cambios.
- **Nada técnico para la familia:** si un adulto tiene que entender algo técnico para que funcione, es un fallo de diseño.
- **Reutilizar:** La Base y el móvil protegido son Android antiguos que la familia ya tiene.

## Licencia

Etxekoak es software libre: puedes usarlo, estudiarlo, modificarlo y compartirlo bajo los términos de la [GNU Affero General Public License v3.0](LICENSE) (AGPL-3.0).
