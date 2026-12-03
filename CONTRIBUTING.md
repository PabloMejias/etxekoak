# Contribuir a Etxekoak / Contributing to Etxekoak

---

## Español

Gracias por querer ayudar. Etxekoak es un proyecto pequeño: la app tiene que resolver sola la mayoría de los
problemas de una familia sin conocimientos técnicos, así que se agradecen parches pequeños y bien explicados
más que reescrituras grandes.

### Requisitos

- Flutter 3.44 (Dart 3.12).
- Java 17 para compilar Android.
- Xcode con iOS 15 como mínimo, solo si vas a tocar iOS.

### Compilar y ejecutar

```bash
cd family_mesh
flutter pub get
flutter run
```

### Antes de enviar un cambio: todo en verde

```bash
cd family_mesh
flutter analyze   # sin avisos ni errores
flutter test      # 78 tests en verde
```

Un cambio que deje avisos en `flutter analyze` o algún test en rojo no se puede aceptar. Si añades
comportamiento nuevo, añade su test: la suite es la única red de seguridad del proyecto.

### Cómo contribuir

1. Abre una incidencia o un *pull request* explicando el problema y la solución, en español o en inglés.
2. Un cambio por *pull request*; sin reformatear archivos que no tocas.
3. Los textos que ve la familia van **en español**, sin palabras técnicas (glosario en la sección 1.1 de
   [`PLAN_MAESTRO.md`](PLAN_MAESTRO.md)).
4. No se aceptan funciones que dependan de servicios propietarios, analítica de terceros, anuncios ni IA que
   envíe contenido fuera del móvil. El proyecto no llama a ningún modelo.

### Licencia de las aportaciones

Al enviar una aportación aceptas que se publique bajo la **GNU Affero General Public License v3.0**
(AGPL-3.0, ver [`LICENSE`](LICENSE)), la misma licencia que el resto del proyecto. No hay acuerdo de
cesión de derechos (CLA) ni copyright compartido: conservas la autoría de tu código.

---

## English

Thanks for helping. Etxekoak is a small project: the app has to solve most problems for a family with no
technical skills, so small, well-explained patches are more welcome than large rewrites.

### Requirements

- Flutter 3.44 (Dart 3.12).
- Java 17 to build for Android.
- Xcode with iOS 15 or later, only if you touch iOS.

### Build and run

```bash
cd family_mesh
flutter pub get
flutter run
```

### Before you send a change: everything green

```bash
cd family_mesh
flutter analyze   # no warnings, no errors
flutter test      # 78 tests passing
```

A change that leaves warnings in `flutter analyze` or any failing test cannot be accepted. If you add new
behaviour, add its test: the suite is the project's only safety net.

### How to contribute

1. Open an issue or a pull request explaining the problem and your fix, in Spanish or English.
2. One change per pull request; don't reformat files you don't touch.
3. Text the family sees is **in Spanish**, with no technical words (glossary in section 1.1 of
   [`PLAN_MAESTRO.md`](PLAN_MAESTRO.md)).
4. Features that depend on proprietary services, third-party analytics, ads, or AI that sends content off
   the phone are not accepted. The project never calls a model.

### Licensing of contributions

By submitting a contribution you agree that it is published under the **GNU Affero General Public License
v3.0** (AGPL-3.0, see [`LICENSE`](LICENSE)), the same licence as the rest of the project. There is no
Contributor License Agreement and no copyright assignment: you keep authorship of your code.
