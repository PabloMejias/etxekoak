# Etxekoak

> Antes llamado FamilyMesh. El código y los identificadores de las apps todavía usan ese nombre interno; se cambiará al separar las tres apps (Fase 2).

**La forma fácil de que tus hijos hablen con su familia, sin darles un smartphone.**

FamilyMesh une en un solo chat familiar a los adultos (iPhone o Android), a los hijos con un móvil básico tipo Nokia (por SMS), a los hijos con un Android antiguo convertido en móvil protegido y a los abuelos sin app. Es gratis, sin anuncios, y reutiliza aparatos que la familia ya tiene.

> **Estado (noviembre de 2026):** el diseño completo está en [`PLAN_MAESTRO.md`](PLAN_MAESTRO.md) (v2). El código actual es el **prototipo v1** (una sola app con todos los roles), con 78 tests en verde, pero **aún no se ha probado en teléfonos reales** ni reorganizado según el plan v2. El siguiente paso es la Fase 1: validación con hardware real.

---

## Cómo funciona

```
              ┌──────── Conexión fuera de casa (cifrada de extremo a extremo) ────────┐
              └──────▲──────────────────────────────────────────────▲────────────────┘
                     │                                               │
 📱 FamilyMesh ──────┤                                               │
 (adultos)           └────── Wi-Fi de casa ──────► 🏠 La Base (Android viejo con SIM, enchufado en casa)
 🧒 Móvil protegido                                    guarda todo y hace de cartero de la familia
 (Android del hijo)                                                │ SMS
                                                             📟 Nokia del hijo · 👵 abuelos sin app
```

- **La Base** es un móvil Android antiguo con SIM que se queda enchufado en casa. Es la única fuente de verdad de la familia y la que envía los SMS a los Nokia.
- Un **Nokia** no necesita app: el niño recibe los mensajes como SMS (`[Casa] Mamá: ¿a qué hora llegas?`) y responde normalmente; FamilyMesh coloca cada respuesta en el chat correcto.
- El **móvil protegido** es un Android antiguo bloqueado para que el niño solo pueda hablar con su familia: chat, llamadas a contactos aprobados, SOS y cámara.
- Todo el tráfico va **cifrado con la clave de la familia**. Fuera de casa pasa por un servidor que solo reenvía mensajes que no puede leer.

## Las tres apps

| App | Para quién | Dónde se consigue |
|---|---|---|
| **FamilyMesh** | Adultos | App Store y Google Play |
| **FamilyMesh Hub** ("La Base") | El móvil viejo que se queda en casa | Se instala sola al escanear un código con el móvil recién restablecido (alternativa: Google Play) |
| **FamilyMesh Kids** | El Android del hijo | Se instala sola al escanear un código con el móvil recién restablecido |

## Lo único que hace la familia

Todo se configura desde la app de un adulto, que dice qué aparatos y qué tarifas hacen falta y guía cada paso. A la familia solo le quedan los gestos físicos:

1. Conseguir los aparatos y las tarjetas SIM que indica la app.
2. Meter las SIM, cargar y enchufar.
3. Restablecer de fábrica La Base y el Android del hijo, tocar 6 veces la pantalla de bienvenida y escanear el código.
4. Hacer una foto a la pegatina del router.
5. En el Nokia: marcar `*#06#` para la foto, y que el niño responda "OK".

Todo lo demás (comprobar que cada aparato sirve, instalar, dar permisos, ajustes, grupos, actualizaciones y diagnóstico de problemas) lo hace FamilyMesh.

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
├── family_mesh/             # App Flutter (prototipo v1)
│   ├── lib/core/            # Base de datos, protocolo SMS, red, seguridad, runtime
│   ├── lib/features/        # Pantallas: chat de adultos, La Base, kiosco, emparejamiento
│   ├── android/             # Kotlin: SMS, servicio 24/7, kiosco, Bluetooth
│   └── test/                # 78 tests
├── tools/publisher/         # Asistente de configuración del publicador (Apple, Firebase)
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

**Configuración del publicador** (una sola vez: clave de avisos de Apple, Firebase y configuración del relé):

```bash
tools/publisher/setup.sh           # guiado
tools/publisher/setup.sh --check   # solo comprueba
```

---

## Principios

- **Gratis para las familias:** sin anuncios, sin pagos dentro de la app, sin analítica de terceros ni enlaces de afiliado.
- **Privacidad:** los mensajes viven en La Base de cada casa y viajan cifrados de extremo a extremo.
- **Nada técnico para la familia:** si un adulto tiene que entender algo técnico para que funcione, es un fallo de diseño.
- **Reutilizar:** La Base y el móvil protegido son Android antiguos que la familia ya tiene.

## Licencia

Etxekoak es software libre: puedes usarlo, estudiarlo, modificarlo y compartirlo bajo los términos de la [GNU Affero General Public License v3.0](LICENSE) (AGPL-3.0).
