# Etxekoak — Aplicación Móvil Flutter

Este directorio contiene el código fuente de la aplicación **Etxekoak** en Flutter.

> El directorio y los identificadores internos (`com.familymesh.*`, el esquema de enlace `familymesh://`, los
> canales nativos `com.familymesh/native`) conservan el nombre antiguo **FamilyMesh** a propósito: se cambian
> al separar las tres apps (Fase 2). Los textos de la interfaz y el título de la app ya dicen Etxekoak.

Para consultar la **documentación arquitectónica completa**, especificación técnica, diagramas de flujo y detalles de endurecimiento criptográfico, consulta el archivo principal:
👉 **[README.md principal del repositorio](../README.md)** o el **[PLAN_MAESTRO.md](../PLAN_MAESTRO.md)**.

Para contribuir (compilar, `flutter analyze`, `flutter test` y licencia de las aportaciones), consulta **[CONTRIBUTING.md](../CONTRIBUTING.md)**.

---

## 🛠️ Comandos de Desarrollo

### Instalar dependencias
```bash
flutter pub get
```

### Ejecutar análisis estático (0 advertencias, 0 errores)
```bash
flutter analyze
```

### Ejecutar suite completa de pruebas (78 tests)
```bash
flutter test
```

### Ejecutar pruebas de seguridad y hardening
```bash
flutter test test/security_hardening_test.dart
flutter test test/kiosk_security_widget_test.dart
```

### Ejecutar la aplicación
```bash
flutter run
```

---

## Licencia

Etxekoak es software libre bajo la [GNU Affero General Public License v3.0](../LICENSE) (AGPL-3.0).
