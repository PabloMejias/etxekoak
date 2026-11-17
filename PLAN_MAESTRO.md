# PROYECTO: "FamilyMesh" — Chat familiar entre smartphones y móviles básicos (v2)

> **v2 (2026-11):** reestructurado para que **cualquier hogar sin conocimientos técnicos** pueda montarlo.
> Se simplifica todo alrededor de un único Home Hub y se automatiza la puesta en marcha.
> La versión anterior del plan está en el historial de git (commit `5b048e9`).

> **Cómo se presenta:** *FamilyMesh, la forma fácil de que tus hijos hablen con su familia, sin darles un smartphone.*
> FamilyMesh busca, comprueba, instala y configura **él solo** todo lo que puede. Al adulto solo le quedan gestos físicos (enchufar, meter SIM, restablecer, escanear).

## 0. INSTRUCCIONES PARA EL AGENTE DE IA DEL IDE
El usuario no programa. Tú eres el arquitecto y desarrollador principal.
1. **Autonomía total:** ejecuta comandos, crea archivos, configura permisos y escribe código completo (sin `// TODO`).
2. **Fase por fase:** al terminar cada paso ejecuta `flutter analyze` y `flutter test`; no pases de fase sin que todo esté en verde.
3. **Interfaz en español.**
4. **Principio rector:** si una familia tiene que entender algo técnico para que funcione, es un fallo de diseño. Lo que pueda comprobarse, instalarse o configurarse solo, se hace solo.
5. **Lenguaje:** respeta el glosario de la sección 1.1. Ninguna palabra técnica llega a la interfaz.

---

## 1. PRINCIPIOS DE DISEÑO

1. **El Hub es la única fuente de verdad.** Un móvil Android viejo con SIM, enchufado en casa. Guarda todo, ordena todo y es **el único que envía SMS a los Nokia** (Kids solo envía SMS al Hub cuando se queda sin datos). Los demás dispositivos son pantallas de ese Hub.
2. **El niño nunca tiene un smartphone libre.** O un **Nokia**, cuya interfaz es el SMS (sin app, sin Bluetooth: solo un contacto llamado "FAMILIA"), o un **Android capado** con FamilyMesh Kids, que solo permite hablar con la familia.
3. **La familia nunca ve nada técnico.** Firebase, claves de Apple y el relé los configura el **publicador** (nosotros) una sola vez. Cada hogar solo instala, escanea un QR y responde "OK".
4. **Gastar pocos SMS.** Cada SMS puede costar dinero y Android limita los envíos automáticos: el sistema agrupa, presupuesta y prioriza.
5. **Autorreparación.** El Hub vigila su propia salud y avisa a los padres antes de que algo falle.
6. **FamilyMesh lo hace todo solo.** Detecta, comprueba, instala, configura, actualiza y diagnostica sin intervención. Lo único que queda para los adultos son los gestos físicos de la sección 3.2.

### 1.1 Glosario de la interfaz (palabras prohibidas y su sustituto)
En este documento se usan los nombres técnicos; **en la interfaz, la web y la ayuda se usan solo los de la derecha.**

| Nombre técnico (prohibido en la interfaz) | En la interfaz |
|---|---|
| Hub, Home Hub, servidor | **La Base**: *"el móvil que se queda en casa y hace de cartero de la familia"* |
| FamilyMesh Kids, kiosco, Device Owner, aprovisionamiento | **El móvil de Ana** / *"móvil protegido para niños"* |
| Relé, servidor del publicador | (no se menciona; si hace falta: *"conexión fuera de casa"*) |
| QR de aprovisionamiento, clave familiar | *"el código de tu familia"* |
| 4G, VoLTE, IMS, SIM de datos | *"un móvil moderno"* / *"este móvil es demasiado antiguo"* · *"una tarjeta con SMS ilimitados"* |
| Lista de compatibles, IMEI, TAC | *"comprobando que este móvil sirve…"* |
| Sincronización, protocolo, versión de protocolo | *"actualiza La Base"* / *"actualiza la app"* |
| Lista blanca | *"personas que pueden hablar con Ana"* |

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
| **FamilyMesh Kids** | Android `com.familymesh.kids` | Android (viejo) de un hijo, convertido en **móvil capado** | Se instala sola al configurar el móvil de fábrica con un QR (sección 3.3). APK servido desde el servidor del publicador, firmado por el desarrollador verificado. **No pasa por Google Play** |
| **FamilyMesh Hub** ("La Base") | Android `com.familymesh.hub` | El móvil viejo con SIM | **Principal:** se instala sola con el **QR de fábrica**, igual que Kids, y queda como **dueña del dispositivo** (APK servido desde el servidor del publicador). **Alternativa** para quien no quiera borrar el móvil: Google Play como app de SMS predeterminada, con la lista de ajustes manual. Ambas vías firmadas con **la misma clave** (en Play se elige "usar mi propia clave de firma") |

**Requisitos del Hub:** móvil o tablet **Android 8 o superior, 4G, con SIM que admita SMS** (no basta una SIM solo de datos). Un aparato solo 2G/3G no sirve: esas redes se están apagando en España (3G ya apagado en Vodafone y casi en Movistar; 2G entre 2026 y 2030 según operador). La Base lo comprueba en su primer arranque (función de mensajería del sistema + SIM activa + 4G) y, si no se cumple, lo dice claramente y se libera sola (vuelve a estado de fábrica). **iPhone e iPad no pueden ser Hub**: iOS no permite a las apps enviar SMS sin que una persona pulse "Enviar", ni leer los SMS entrantes, y suspende las apps en segundo plano. Sí funcionan como dispositivos de los padres. Para familias sin Android, se recomendará en la web un Android reacondicionado barato.

### 2.2 Roles (solo tres, sin asignación manual)
- **Hub:** lo decide la app que se instala (FamilyMesh Hub), unida a la familia escaneando el QR de la app de un adulto.
- **Adulto:** quien crea la familia en la app FamilyMesh, o quien entra con una invitación de otro adulto.
- **Hijo:** con Nokia (se da de alta por SMS) o con Android capado (FamilyMesh Kids, instalado con el QR de fábrica). **Los dos tipos son parte del producto desde la primera versión.**
- **Familiar por SMS** (abuelos, tíos...): cualquier móvil, sin app. Funciona igual que un Nokia: se da de alta con su número y responde "OK". Si tiene smartphone y quiere, puede usar la app como un adulto más (con permisos de solo chat, sin administrar la familia).

**Alcance de la lista blanca:** solo puede aplicarse en el **Android capado** (Kids filtra llamadas y mensajes). Un Nokia es un móvil normal: cualquiera puede llamarle o mandarle un SMS directamente sin pasar por el Hub. La app no debe prometer control sobre el Nokia.

### 2.3 Datos
- El Hub asigna a cada mensaje un **número de secuencia**: es el orden oficial y el cursor de sincronización.
- Los mensajes llevan un **id generado por quien los escribe** (UUID), así que reenviarlos es inofensivo (idempotencia).
- Contactos, grupos y lista blanca se cambian mediante **órdenes al Hub**, que es el único que escribe. Sin fusiones CRDT de directorio.
- Todos los móviles de padres guardan una **copia completa**: sirve como copia de seguridad del Hub.
- **Cada grupo tiene su propia clave de grupo**, además de la clave familiar. En el MVP todos los grupos son de una sola familia, pero el formato de mensajes, el cifrado y el relé se diseñan desde ya para **grupos entre varias familias** (Fase 6): un mensaje se identifica por grupo, no por familia, y el relé puede alojar grupos compartidos cifrados. Así los grupos de clase no obligan a rehacer el sistema.

### 2.4 Red
- **En casa:** WebSocket directo al Hub (IP del QR; si cambia, se redescubre con la baliza UDP).
- **Fuera de casa:** a través del relé. El Hub mantiene una conexión de salida permanente con él, así que no hay que tocar el router.
- **Todas las tramas van cifradas de extremo a extremo** (AES-256-GCM con la clave familiar del QR). El relé no puede leerlas ni falsificarlas: solo ve qué dispositivo de qué familia habla y cuándo.
- **Si el relé cae:** en casa todo sigue funcionando y los SOS siguen saliendo por SMS.
- **La familia son personas, no una casa.** Con hijos que viven en dos casas, el Hub está en una y la otra funciona a través del relé como "fuera de casa". Desde la app de un adulto se pueden **añadir más redes Wi-Fi** al Android capado del hijo.

### 2.5 Versiones del protocolo
- Cada trama lleva **número de versión del protocolo**. El Hub admite como mínimo la versión actual y la anterior.
- Si un cambio rompe la compatibilidad, el panel lo dice claramente ("Actualiza el Hub" / "Actualiza la app") en lugar de fallar en silencio.
- Las tres apps y el relé comparten el mismo código de protocolo (`shared/`), con tests de compatibilidad entre versiones.

### 2.6 Avisos push
- El relé envía avisos **sin contenido** ("Nuevo mensaje de la familia"). El contenido se descarga cifrado al abrir la app.
- **iPhone:** APNs directo desde el relé con la clave `.p8` del publicador (no hace falta Firebase).
- **Android:** Firebase Cloud Messaging (gratis), con una credencial de servicio en el relé.
- El relé avisa también a los padres si el Hub lleva **10 minutos desconectado**.

---

## 3. PUESTA EN MARCHA: TODO DESDE LA APP DE LOS PADRES

**Un único punto de entrada.** La familia solo se descarga **FamilyMesh** en el móvil de un padre. Desde ahí la app crea la familia, calcula qué aparatos y líneas hacen falta, y guía y configura cada uno. La familia nace en el móvil del padre (que genera la clave familiar) y los demás aparatos se unen escaneando QR que muestra esa app.

### Pantalla 1 · Bienvenida
- **Crear mi familia:** nombre de la familia y del adulto. Se genera la **clave familiar** y se guarda en almacenamiento seguro.
- **Unirme a una familia:** para el segundo adulto (abre el enlace de invitación).

### Pantalla 2 · "¿Quién hay en tu familia?" y lista de lo necesario
Se indican los otros adultos y cada hijo con su aparato (**Nokia** o **Android**). La app calcula y muestra **qué hace falta**, marcando lo que la familia ya tiene:

| Si la familia tiene… | Aparato | Línea SIM |
|---|---|---|
| Siempre | 1 **Hub**: móvil o tablet Android 8+, **4G**, que admita SMS | **SMS ilimitados** (datos no necesarios) |
| Hijo con Nokia | Móvil básico **4G con VoLTE** compatible con su operador (sin VoLTE, al apagarse el 2G se queda sin llamadas ni SMS) | Llamadas + SMS |
| Hijo con Android | Android 7+, **4G**, que se pueda restablecer de fábrica | Llamadas + SMS; datos opcionales (sin datos, fuera de casa usa SMS) |
| Familiar por SMS | El móvil que ya tenga | La que ya tiene |
| Cada adulto | Su móvil (iPhone o Android) | La que ya tiene |

**Por qué no se usan apps en el Nokia:** los Nokia actuales (Series 30+) no admiten apps; los que sí (Series 40 con Java J2ME, anteriores a 2014) son solo 2G/3G y dejarán de funcionar con el apagado de esas redes, y sus apps sin firmar piden permiso en cada envío. El SMS es lo único que funciona en cualquier Nokia y lo seguirá haciendo.

**Móviles KaiOS** (por ejemplo Nokia 2780 Flip) **se tratan igual que un Nokia: por SMS.** KaiOS sigue en venta, pero en sus versiones actuales no se pueden instalar apps propias y la única vía, la tienda KaiStore, exigía según su normativa de publicación que las apps muestren anuncios de KaiAds: incompatible con un servicio gratuito y sin anuncios (verificar si cambia).

Para lo que falte, la app explica qué comprar y por qué (Android reacondicionado) y **recomienda tarifas concretas** (sección 3.4).

### Pantalla 3 · Panel "Tu familia" (centro de todo, también después del alta)
Una tarjeta por aparato con su estado en tiempo real; se puede dejar a medias y retomar:
> 🏠 Hub · *pendiente* · Papá ✓ · Mamá · *invitación enviada* · Lucas (Nokia) · *esperando "OK"* · Ana (Android) · *pendiente*

**El Hub va siempre primero** (la app explica que sin él no hay SMS ni hijos). Después del alta, el panel muestra el estado del Hub, los SMS del mes y permite añadir, quitar o liberar aparatos.

### Paso A · Configurar La Base (el Hub)
**Vía principal: QR de fábrica, mismo gesto que el móvil del niño.**
1. Guía ilustrada: meter la SIM, enchufar, restablecer de fábrica (instrucciones según la marca) y tocar 6 veces la pantalla de bienvenida.
2. La app del adulto muestra el código de la familia; el móvil viejo lo escanea. Ese código incluye la descarga de La Base, la clave familiar y el Wi-Fi de casa (ver paso D.1).
3. Android descarga La Base y la deja como **dueña del dispositivo**. A partir de ahí **La Base se configura sola, sin casillas ni ajustes manuales:**
   - se concede los permisos de SMS y se hace **app de SMS predeterminada** (`DevicePolicyManager.setDefaultSmsApplication`);
   - pantalla encendida mientras esté enchufada, hora automática, actualizaciones del sistema controladas y actualizaciones propias silenciosas;
   - impide que se desinstale o se restablezca por accidente;
   - como dueña del dispositivo, Android le aplica menos restricciones de batería en segundo plano (verificar por marca en la Fase 1).
4. **Comprobación de idoneidad** en el primer arranque (sección 3.1). Si no sirve, se libera sola y la app del adulto explica qué comprar.
5. **El adulto ve el progreso en su propio móvil:** *descargando → configurando → comprobando la tarjeta → La Base lista ✓*.
6. **Verificación final:** la app del adulto abre el SMS con un código ya escrito hacia el número de La Base; al llegar, La Base aprende el número del adulto y queda probado el SMS en los dos sentidos. El número de La Base nunca lo teclea nadie: lo descubre esta prueba.

**Vía alternativa (sin restablecer el móvil):** instalar desde Google Play y seguir una lista de ajustes por marca con enlaces directos a cada pantalla, comprobando automáticamente lo que se pueda. Menos fiable; la app recomienda la vía principal.

### Paso B · Otro adulto
"Invitar" comparte un enlace (WhatsApp, SMS...). El otro adulto instala la app, abre el enlace y entra directamente (la invitación lleva un código de un solo uso). Su número se verifica igual que en el paso A.5.

### Paso C · Hijo con Nokia
1. Guía ilustrada de lo físico: meter la SIM, cargar, encender.
2. **Identificación automática del modelo:** *"Marca \*#06# en el Nokia y apunta la cámara"*. La app lee el IMEI con reconocimiento de texto en el propio móvil (sin conexión; ML Kit en Android, Vision en iOS) y comprueba sus 8 primeros dígitos (TAC, que identifican el modelo exacto) contra la lista de compatibles. El adulto no elige modelo ni necesita saber qué tiene. El IMEI no se guarda: solo se usa el TAC.
3. El padre introduce el número (o lo elige de sus contactos).
3. El Hub envía: *"Hola Lucas, guarda este número como FAMILIA y responde OK"*. La tarjeta pasa de *esperando OK* a ✓ al recibir la respuesta, y el Hub le envía sus atajos de grupo y el comando `AYUDA`.

### Paso C2 · Familiar por SMS
Igual que el paso C: número, SMS de bienvenida y "OK". Por defecto solo entra en el grupo "Familia".

### Paso D · Hijo con Android
1. **Wi-Fi sin teclear** (se hace una sola vez y sirve también para La Base): *"Haz una foto a la pegatina de tu router"*. La app lee el QR del Wi-Fi de la pegatina (formato `WIFI:S:...;P:...;`) o, si solo trae texto, la red y la contraseña impresas. Teclearla a mano es el último recurso (ni iOS ni Android permiten a una app leer la contraseña guardada). Con eso genera el código de aprovisionamiento (sección 3.3).
2. Guía ilustrada: restablecer de fábrica (instrucciones según la marca), tocar 6 veces la bienvenida, escanear.
3. La tarjeta muestra el avance en directo: *descargando → instalando → bloqueando → Ana conectada ✓*. Si la marca o la versión no lo admiten, se indica en ese momento.

### Grupos y atajos automáticos
Al dar de alta la familia se crean solos el grupo **"Familia"** y un chat directo entre cada adulto y cada hijo. Los atajos de los Nokia se generan con la inicial (`M` mamá, `P` papá, `F` familia; se desambiguan si se repiten). Los padres solo tocan esto si quieren más grupos.

### Restaurar el Hub
En el panel, *Hub → Sustituir*: se repite el paso A con otro Android y la familia completa se copia desde el móvil del padre.

### 3.1 Validación de aparatos: la app rechaza lo que no cumple
**Regla:** un aparato que no cumple los requisitos **no se da de alta**. Se rechaza en el momento de configurarlo, con el motivo en lenguaje claro y qué hacer (qué comprar o qué cambiar). Su tarjeta en el panel queda como *"No apto"*.

| Aparato | Cómo se comprueba | Motivos de rechazo |
|---|---|---|
| **Hub (La Base)** | Primer arranque tras el QR de fábrica (o al abrir la app, en la vía de Google Play): versión de Android, función de SMS del sistema, SIM activa, registro en red 4G. **Prueba real:** el SMS de verificación del padre (ida y vuelta) debe funcionar con el Hub conectado en 4G | Android < 8 · sin función de SMS · sin SIM · sin 4G · falla la prueba de SMS |
| **Android del hijo (Kids)** | Comprobación en el primer arranque tras el QR de fábrica (el método QR ya exige Android 7+) | Sin 4G · sin SIM · marca en la lista de incompatibles. Si no cumple, **Kids libera el móvil sola** (lo devuelve a estado de fábrica) y la app del padre explica el motivo |
| **Nokia del hijo** | No ejecuta software: la app **lee el IMEI con la cámara** (`*#06#`) y compara su TAC con la lista de compatibles (4G con VoLTE verificado en operadores españoles). El "OK" del niño confirma que el SMS funciona | TAC fuera de la lista. Salidas: ver modelos recomendados o **"Pedir que se revise este móvil"** (llega al publicador con el TAC) |
| **Móviles de los adultos** | Las tiendas impiden instalar en sistemas no soportados (iOS 15+, Android según `minSdk`) | Automático |
| **Familiar por SMS** | Solo el "OK" | No responde |

**Cómo se construye la lista de Nokia compatibles:** no existe una lista pública de modelos con VoLTE por operador. Se cruzan (1) las fichas técnicas de HMD (y de otras marcas de móviles básicos), (2) las páginas de "terminales compatibles con VoLTE" de Movistar, Vodafone, Orange y sus marcas, y (3) pruebas propias (Fase 1) y peticiones de revisión de las familias. **Se revisa cada vez que HMD lanza o retira modelos** (en 2026 lanzó cuatro Nokia 4G con Series 30+ y retiró varios, entre ellos el 3210 de 2024).

**La lista se guarda por TAC** (los 8 primeros dígitos del IMEI de cada modelo), que se recogen en las pruebas propias y en las peticiones de revisión.

**Listas de compatibilidad remotas:** los modelos de Nokia aceptados y las marcas/modelos de Android incompatibles con el QR de fábrica se sirven desde el relé. El publicador las amplía o corrige **sin publicar versión nueva** de las apps. Las apps guardan la última copia para funcionar sin conexión.

**Después del alta**, si un aparato deja de cumplir (se quita la SIM, se pierde el 4G), no se expulsa: lo detecta la vigilancia de salud (sección 5) y avisa a los padres.

### 3.2 Lo único que hace la familia (todo lo demás lo hace FamilyMesh)
Se muestra tal cual en la web y al empezar el alta:
1. Conseguir los aparatos y las tarjetas que indica la app.
2. Meter las tarjetas SIM, cargar y enchufar.
3. Restablecer de fábrica La Base y el móvil del niño, tocar 6 veces y escanear el código.
4. Hacer una foto a la pegatina del router.
5. En el Nokia: marcar `*#06#` para la foto, y que el niño responda "OK" y guarde el contacto "FAMILIA".

### 3.4 Recomendador de tarifas
La app conoce las tarifas de los operadores españoles y recomienda, para **cada línea que haga falta**, las que incluyen **SMS ilimitados**.

**Catálogo de tarifas (remoto, mantenido por el publicador):** no existe una fuente oficial ni API de tarifas móviles (el comparador de la CNMC solo cubre energía), y extraer datos de las webs de los operadores es frágil y choca con sus condiciones de uso. Por eso el catálogo es una lista **revisada a mano** y servida desde el relé, igual que las listas de compatibilidad (se actualiza sin publicar versiones nuevas). Cada tarifa guarda:
- operador, nombre y precio; **red sobre la que funciona** (Movistar, Vodafone, Orange, Digi...);
- llamadas, **SMS (ilimitados / límite / de pago)** y datos; permanencia;
- **letra pequeña de los SMS**: límite de destinatarios distintos al mes, prohibición de envíos automatizados o masivos;
- enlace a la página oficial y **fecha de la última revisión**.

**Mantenimiento semiautomático:** una herramienta del publicador (`tools/tariffs/`) comprueba cada semana si ha cambiado la página oficial de cada tarifa y avisa de cuáles revisar. Una tarifa sin revisar en 45 días deja de mostrar el precio ("consulta el precio en su web").

**Cómo recomienda:**
| Línea | Criterio |
|---|---|
| **La Base** | SMS ilimitados **sin límites que choquen con su uso** (pocos destinatarios, todos de la familia, pero envío automático); datos innecesarios; la más barata en una **red con buena cobertura en casa** |
| **Nokia del hijo** | Llamadas y SMS ilimitados; red **compatible con el VoLTE de ese modelo** (cruce con la lista de compatibles por TAC y red) |
| **Android del hijo** | Llamadas y SMS ilimitados; datos opcionales y pocos |

- **Cobertura:** la app pregunta *"¿Con qué compañía tenéis buena cobertura en casa?"* (en Android puede proponer la red del móvil del adulto) y prioriza tarifas sobre esa red.
- **Primera opción siempre:** *"Pregunta a tu compañía actual por una línea adicional"*: en muchos paquetes familiares es lo más barato.
- **Neutralidad:** sin enlaces de afiliado ni acuerdos con operadores, coherente con "gratis y sin publicidad". Se muestra siempre la fecha de revisión y el aviso *"comprueba las condiciones en la web del operador antes de contratar"*.
- **Después del alta:** si La Base detecta que un SMS falla por saldo, o el contador del mes se acerca al límite de destinatarios de su tarifa, avisa a los padres.

### 3.3 FamilyMesh Kids: el Android capado (punto fuerte del producto)
**Instalación sin ordenador** con el método de Android para móviles de empresa (aprovisionamiento por QR, Android 7 o superior):
1. En la app del padre (paso D): la app genera un **QR de aprovisionamiento** con: dirección de descarga del APK de Kids, huella de su firma, Wi-Fi de casa y un **código de invitación de un solo uso** de la familia.
2. El padre restablece de fábrica el Android y **toca 6 veces** la pantalla de bienvenida: se abre el lector de QR del sistema.
3. Android se conecta al Wi-Fi, descarga Kids, la convierte en **Device Owner** y la abre. Kids se une a la familia con el código de invitación, sin más pasos.

**Qué queda bloqueado (gracias a Device Owner):** launcher propio con pantalla fija (lock task); sin Play Store ni instalación de apps; sin restablecer de fábrica, sin modo seguro, sin opciones de desarrollador ni depuración USB; sin añadir cuentas; ajustes del sistema ocultos. El niño solo ve: **Chat familiar, Llamar a la familia, SOS y Cámara**.

**Funciones:**
- Chat por Wi-Fi o datos (Hub en casa, relé fuera). **Sin datos, cambia solo a SMS** dirigidos al Hub (Kids puede concederse a sí misma el permiso de SMS al ser dueña del dispositivo).
- SOS con ubicación (Kids puede activarse a sí misma el permiso de ubicación).
- **"¿Dónde está?" a petición:** un adulto pulsa y recibe la ubicación actual. Sin seguimiento continuo (menos invasivo y sin gastar batería).
- **Horario de colegio:** en las horas que elijan los padres, solo llamadas a los padres y SOS.
- **Batería en el panel** de los padres, con aviso cuando baja del 15 %.
- **Varias redes Wi-Fi** (por ejemplo, la casa de cada padre), añadidas desde la app de un adulto.
- **Lista blanca real:** llamadas y mensajes solo con contactos aprobados; lo demás se rechaza.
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

### 5.1 Soporte sin equipo de soporte
El proyecto es gratuito y lo mantiene una sola persona: la app tiene que resolver la mayoría de problemas sola.
- **Botón "Algo no funciona"** en el panel: diagnóstico automático de Hub, relé y aparatos, con la explicación y la solución en lenguaje claro ("El Hub no tiene señal: acércalo a una ventana").
- **"Enviar informe"** solo si el diagnóstico no lo resuelve: datos técnicos y registros **sin el contenido de los mensajes**, que llegan al publicador.
- **Página de ayuda** con las dudas más frecuentes, enlazada desde cada paso del alta.

---

## 6. CONFIGURACIÓN ÚNICA DEL PUBLICADOR
Se hace **una sola vez** y la guía `tools/publisher/setup.sh` (`--check` solo comprueba). Los secretos se guardan en `secrets/` (excluido de git).

| Paso | Cómo | Resultado |
|---|---|---|
| Cuenta Apple Developer | Ya disponible (equipo `NFSYTLKB57`) | — |
| Cuenta Google Play Console | Ya disponible. Cubre también la verificación de desarrollador que Google exigirá en 2027 a los APKs instalados fuera de la tienda | — |
| Ficha de La Base en Play (vía alternativa) | Play Console → crear app `com.familymesh.hub` con la clave propia → declarar permisos SMS como **app de SMS predeterminada** | Vía sin restablecer |
| App ID con Push Notifications | developer.apple.com → Identifiers → `com.familymesh.app` con *Push Notifications* | Bundle ID registrado |
| Clave APNs | developer.apple.com → Keys → nueva clave con *APNs* → descargar `.p8` (solo se puede una vez) | `secrets/apns/AuthKey_<KEYID>.p8` + Key ID |
| Proyecto Firebase | `firebase projects:create` (automático) | Proyecto para FCM |
| App Android en Firebase | `firebase apps:create` + `firebase apps:sdkconfig` (automático) | `secrets/google-services.json` |
| Credencial de servicio FCM | Consola Firebase → Configuración → Cuentas de servicio → Generar clave | `secrets/fcm-service-account.json` |
| Catálogo de tarifas | Revisión inicial de las tarifas con SMS ilimitados de los principales operadores y marcas; después, revisión de los avisos semanales de `tools/tariffs/` | Catálogo publicado en el relé |
| Relé | Servidor pequeño de pago (~5 €/mes) con HTTPS. No usar un servidor doméstico: si cae, se quedan sin avisos todas las familias | `secrets/relay.env` |
| Claves de firma de Kids y de La Base | Keystores propios (los APK se sirven desde nuestro servidor; en Play, La Base usa la misma clave eligiendo "usar mi propia clave de firma"). Su huella SHA-256 va en el código de aprovisionamiento. **Si se pierden, los móviles ya configurados no pueden actualizarse** | `secrets/kids-release.jks`, `secrets/hub-release.jks` + copia de seguridad fuera del ordenador |
| Descarga de Kids y La Base | El relé (o el mismo servidor) sirve los APK firmados por HTTPS y su versión actual para las actualizaciones silenciosas | URLs estables de los APK |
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
- **Se congela:** portal micro-web KaiOS (se mantiene el código, sin desarrollo nuevo; los KaiOS se atienden por SMS como un Nokia).

---

## 8. HOJA DE RUTA

### FASE 1: Validación con hardware real (antes de programar más)
Con un Android con SIM (Hub), un móvil de padre, un Nokia y **2-3 Android viejos de marcas distintas** (para Kids):
- ¿Cuál es el límite real de SMS automáticos? ¿Cambia si el Hub es la app de SMS predeterminada?
- ¿Envía y recibe SMS el Hub **solo por 4G** (SMS sobre IMS/VoLTE), como pasará cuando se apague el 2G? ¿Y el Nokia 4G con el operador elegido?
- ¿Se puede leer el número de la propia SIM (`SubscriptionManager.getPhoneNumber`) con el operador usado?
- ¿Sobrevive el servicio 24 h con pantalla apagada en esa marca?
- ¿Se puede detectar de forma fiable el registro en 4G desde la app (Hub y Kids)? Primeros modelos de Nokia 4G con VoLTE para la lista de compatibles.
- ¿Llega bien el formato `[Casa] Mama: ...` y el Nokia responde al contexto correcto?
- **La Base como dueña del dispositivo:** ¿funciona `setDefaultSmsApplication` y la concesión silenciosa de permisos de SMS? ¿Aguanta 24 h con pantalla apagada sin que la marca la mate?
- **Lectura de IMEI y pegatina del router:** ¿lee bien la cámara el `*#06#` de 2-3 Nokia y las pegatinas de 2-3 routers de operadores españoles?
- **Kids:** ¿funciona el QR de fábrica (6 toques) en cada marca? ¿Qué restricciones de Device Owner respeta cada fabricante? ¿Se puede llamar, recibir llamadas filtradas y cambiar a SMS sin datos?

Resultado: tabla de hallazgos añadida a la sección 9 de este plan.

### FASE 2: Tres apps y puesta en marcha
- Flavors `hub`, `family` y `kids` con manifiestos separados (SMS en Hub y Kids; Device Owner solo en Kids).
- Hub como app de SMS predeterminada (receptor `SMS_DELIVER`, servicio de respuesta rápida y actividad de redacción mínimas).
- **App de los padres como punto de entrada:** crear/unirse a familia, cálculo de aparatos y líneas necesarios, panel "Tu familia" con estado en tiempo real y pasos A-D (sección 3).
- La Base por QR de fábrica como dueña del dispositivo y autoconfiguración completa; vía alternativa por Google Play con lista de ajustes por marca.
- Identificación del Nokia por IMEI con la cámara (TAC) y Wi-Fi desde la pegatina del router.
- Recomendador de tarifas con catálogo remoto (sección 3.4) y herramienta `tools/tariffs/` de revisión semanal.
- Glosario de la sección 1.1 aplicado a toda la interfaz (test que falle si aparece una palabra prohibida en los textos de la app).
- Validación de aparatos (sección 3.1) y listas de compatibilidad remotas.
- Alta del padre con verificación por SMS. Alta del Nokia por SMS de bienvenida + "OK".
- **FamilyMesh Kids:** QR de aprovisionamiento desde la app del padre, alta con código de invitación, launcher fijo, restricciones de Device Owner, lista blanca de llamadas y mensajes, cambio automático a SMS, "¿Dónde está?", horario de colegio, batería en el panel, varias redes Wi-Fi, liberar móvil.
- Familiar por SMS (abuelos). Versión de protocolo en todas las tramas.
- Reorganizar `lib/` según la sección 7 y eliminar lo marcado como "se elimina".

### FASE 3: Capa de SMS
- Resumen por ventana, presupuesto, horas de silencio, grupos por niño, ritmo de envío.
- Comandos `AYUDA`, `GRUPOS`, `SOS`.

### FASE 4: Relé y avisos push
- Servidor `relay/` en Dart: registro de familias por hash de la clave, reenvío de tramas cifradas, cola para dispositivos desconectados, avisos APNs y FCM sin contenido, alerta de Hub desconectado.
- Enlace saliente permanente desde el Hub; los clientes prueban Wi-Fi local y si no, el relé.
- Despliegue en el servidor del publicador con HTTPS.

### FASE 5: Salud, restauración y publicación (cierre del MVP)
- Vigilancia de salud y alertas (incluida temperatura de batería).
- Botón "Algo no funciona" con diagnóstico automático, "Enviar informe" y página de ayuda.
- Restaurar Hub desde el móvil de un padre.
- Piloto en tres escalones: casa del publicador → 3-5 familias conocidas (prueba cerrada de Play) → público. Medir: ¿lo montó la familia sola?, ¿el Hub aguantó 30 días?, SMS gastados al mes.
- Publicación de FamilyMesh (App Store y Google Play) y FamilyMesh Hub (Google Play); APK de Kids en el servidor del publicador con actualizaciones silenciosas.

### FASE 6: Grupos de clase (siguiente prioridad tras el MVP)
**Objetivo:** que ningún niño se quede fuera de los grupos de su clase por no tener WhatsApp. **El grupo que incluye a todos es el de FamilyMesh.**
- **Grupos entre familias** con su propia clave, alojados cifrados en el relé. Cada Base reparte los mensajes a sus Nokia por SMS; los Android capados y las apps los reciben directamente.
- Cada niño entra **con el aparato que tenga**: Nokia (SMS), Android capado o **smartphone normal con la app FamilyMesh** (nuevo rol "hijo con smartphone", con permisos limitados).
- **Los padres de cada niño aprueban su entrada.** Un adulto crea el grupo (por ejemplo, un padre delegado de clase) y comparte una invitación; ningún niño entra sin la aprobación de sus propios padres.
- Moderación básica: quien crea el grupo puede expulsar; los padres pueden sacar a su hijo de cualquier grupo.
- Coste de SMS: cada Base paga los SMS de sus propios hijos; el resumen y el presupuesto (sección 4) evitan sustos en grupos grandes.
- **Estrategia de crecimiento:** clase a clase, a través de las AMPA y de los pactos de familias que acuerdan retrasar el móvil. Ver sección 10.

---

## 9. ESTADO Y HALLAZGOS
- **v1 (commit `5b048e9`):** 89 tests en verde, `flutter analyze` sin avisos, APK e iOS compilan. Nada probado aún en hardware real.
- **Fase 1:** pendiente.

---

## 10. COMPETENCIA Y POSICIONAMIENTO

| | **HMD Fusion X1** (con Xplora) | **Google Family Link** | **Relojes infantiles** (p. ej. Xplora) | **FamilyMesh** |
|---|---|---|---|---|
| Qué es | Smartphone Android para niños con control parental de serie | Control parental gratuito para un Android normal | Reloj con llamadas, mensajes y localización | Chat familiar con Hub en casa: Nokia por SMS + Android capado |
| Coste | ~270 € + 4,99 €/mes para controles completos | Gratis | Reloj + suscripción | **Gratis**, reutilizando un Android viejo |
| Niño con Nokia | No | No | No | **Sí**, en el mismo chat |
| Abuelos sin app | No | No | No | **Sí**, por SMS |
| Bloqueo del móvil | Total (de fábrica) | Parcial (el niño tiene un smartphone completo) | No aplica | Total (Device Owner con QR de fábrica) |
| Localización | Continua, zonas seguras | Sí | Continua | **Solo a petición** (menos invasivo) |
| Dependencia de un proveedor | HMD + Xplora | Google | Fabricante del reloj | Mínima: los datos viven en el Hub de casa, cifrados de extremo a extremo |

**Lo que nos diferencia:** une a toda la familia (smartphones, Nokia, Android capado y abuelos sin app) en un solo chat, es gratis y reutiliza aparatos que la familia ya tiene.

**Estrategia de crecimiento: clase a clase.** El mayor riesgo social es que el niño sin smartphone se quede fuera de los grupos de su clase. FamilyMesh se ofrece a las **AMPA y a los pactos de familias que retrasan el móvil** como la herramienta que hace que nadie se quede fuera (grupos de clase, Fase 6). Una clase entera que adopta FamilyMesh trae a todas sus familias a la vez.

**Lo que no merece la pena copiar en el MVP:** seguimiento continuo, zonas seguras, control de tiempo de pantalla por app y filtros de contenido con IA (los Android capados ya no tienen navegador ni apps). Se reevaluará tras el piloto según lo que pidan las familias.

---

## 11. IDEAS PARA DESPUÉS DEL MVP

### 11.1 Grupos curados por los padres → **pasa a ser la Fase 6 (grupos de clase)**
La idea original (niños con Android en grupos concretos aprobados por sus padres) se amplía a todos los aparatos y se convierte en la siguiente prioridad tras el MVP. Ver Fase 6.

### 11.2 Conexión oficial con WhatsApp (DMA) — en vigilancia
- La ley europea de mercados digitales obliga a WhatsApp a interoperar con otras apps en la UE. **Funciona para chats de uno a uno** (BirdyChat lo completó en mayo de 2026); **los grupos aún no** (julio de 2026).
- Requisitos: acuerdo con Meta, cifrado Signal y que el otro usuario active los "chats de terceros" en su WhatsApp.
- Solo serviría para el **Android capado**: con un Nokia, La Base tendría que descifrar para pasar a SMS, lo que rompe el cifrado de extremo a extremo que exige Meta. Pendiente de aclarar cómo encajan sus condiciones con menores de 13 años.
- **Se reevalúa cuando WhatsApp abra los grupos a terceros.**

### 11.3 Puentes no oficiales con WhatsApp — descartado
Violan las condiciones de WhatsApp, provocan bloqueos de cuentas y obligan a que el niño tenga cuenta de WhatsApp: justo lo que los padres quieren evitar.
