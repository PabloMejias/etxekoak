#!/bin/bash
# Asistente de configuración ÚNICA del publicador de FamilyMesh.
#
# Deja listo todo lo que necesita el relé para enviar avisos push:
#   - Clave APNs de Apple (.p8) para los iPhone
#   - Proyecto Firebase + credencial de servicio para los Android (FCM)
#   - secrets/relay.env con la configuración del relé
#
# Uso:
#   tools/publisher/setup.sh           # guía paso a paso (interactivo)
#   tools/publisher/setup.sh --check   # solo comprueba, no cambia nada
#
# Se puede ejecutar tantas veces como haga falta: los pasos ya hechos se saltan.
# Los secretos se guardan en secrets/ (excluido de git) y nunca se muestran por pantalla.

set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SECRETS="$ROOT/secrets"
ENV_FILE="$SECRETS/relay.env"
PBXPROJ="$ROOT/family_mesh/ios/Runner.xcodeproj/project.pbxproj"

FAMILY_BUNDLE_ID="com.familymesh.app"
FAMILY_ANDROID_PACKAGE="com.familymesh.app"

CHECK_ONLY=0
[ "${1:-}" = "--check" ] && CHECK_ONLY=1

ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$1"; MISSING=$((MISSING + 1)); }
info() { printf '    %s\n' "$1"; }
step() { printf '\n\033[1m%s\033[0m\n' "$1"; }
ask()  { # ask "pregunta" -> respuesta en REPLY
  printf '    %s ' "$1"
  read -r REPLY
}
MISSING=0

# Lee un valor de relay.env sin ejecutarlo
env_get() {
  [ -f "$ENV_FILE" ] || return 0
  grep -E "^$1=" "$ENV_FILE" | tail -1 | cut -d= -f2-
}
# Escribe o sustituye un valor en relay.env
env_set() {
  mkdir -p "$SECRETS"
  touch "$ENV_FILE"
  chmod 600 "$ENV_FILE"
  local tmp
  tmp="$(mktemp)"
  grep -vE "^$1=" "$ENV_FILE" > "$tmp" || true
  printf '%s=%s\n' "$1" "$2" >> "$tmp"
  mv "$tmp" "$ENV_FILE"
  chmod 600 "$ENV_FILE"
}
# Extrae un campo de un JSON con node (sin depender de jq)
json_field() {
  node -e 'try{const o=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const v=process.argv[2].split(".").reduce((a,k)=>a&&a[k],o);if(v!==undefined)process.stdout.write(String(v))}catch(e){}' "$1" "$2"
}

printf '\033[1mFamilyMesh · Configuración del publicador%s\033[0m\n' "$([ $CHECK_ONLY = 1 ] && echo ' (solo comprobación)')"

# ---------------------------------------------------------------------------
step "0. Carpeta de secretos"
if [ $CHECK_ONLY = 0 ]; then
  mkdir -p "$SECRETS/apns"
  chmod 700 "$SECRETS" "$SECRETS/apns"
fi
if grep -qE '^/?secrets/?$' "$ROOT/.gitignore" 2>/dev/null; then
  ok "secrets/ está excluida de git"
elif [ $CHECK_ONLY = 0 ]; then
  printf 'secrets/\n' >> "$ROOT/.gitignore"
  ok "Añadida secrets/ al .gitignore"
else
  bad "secrets/ no está en el .gitignore"
fi

# ---------------------------------------------------------------------------
step "1. Herramientas"
for tool in node flutter dart firebase xcodebuild; do
  if command -v "$tool" >/dev/null 2>&1; then ok "$tool"; else bad "$tool no está instalado"; fi
done
if command -v flutterfire >/dev/null 2>&1 || [ -x "$HOME/.pub-cache/bin/flutterfire" ]; then
  ok "flutterfire"
elif [ $CHECK_ONLY = 0 ] && command -v dart >/dev/null 2>&1; then
  info "Instalando flutterfire (configura Firebase dentro de la app Flutter)..."
  if dart pub global activate flutterfire_cli >/dev/null 2>&1; then ok "flutterfire instalado"; else bad "No se pudo instalar flutterfire"; fi
else
  bad "flutterfire no está instalado (dart pub global activate flutterfire_cli)"
fi

# ---------------------------------------------------------------------------
step "2. Apple: equipo y App ID"
TEAM_ID="$(env_get APNS_TEAM_ID)"
if [ -z "$TEAM_ID" ] && [ -f "$PBXPROJ" ]; then
  TEAM_ID="$(grep -m1 'DEVELOPMENT_TEAM' "$PBXPROJ" | sed -E 's/.*= ([A-Z0-9]+);/\1/')"
fi
if [ -n "$TEAM_ID" ]; then
  ok "Equipo de Apple: $TEAM_ID"
  [ $CHECK_ONLY = 0 ] && env_set APNS_TEAM_ID "$TEAM_ID"
else
  bad "No se encontró el Team ID de Apple"
fi
[ $CHECK_ONLY = 0 ] && env_set APNS_BUNDLE_ID "$FAMILY_BUNDLE_ID"

if [ "$(env_get APPLE_APP_ID_PUSH)" = "yes" ]; then
  ok "App ID $FAMILY_BUNDLE_ID con Push Notifications"
elif [ $CHECK_ONLY = 1 ]; then
  bad "App ID $FAMILY_BUNDLE_ID con Push Notifications sin confirmar"
else
  info "Abre: https://developer.apple.com/account/resources/identifiers/add/bundleId"
  info "  1. Elige 'App IDs' → 'App' → Continuar"
  info "  2. Description: FamilyMesh · Bundle ID (Explicit): $FAMILY_BUNDLE_ID"
  info "  3. En Capabilities marca 'Push Notifications' → Continuar → Registrar"
  open "https://developer.apple.com/account/resources/identifiers/add/bundleId" 2>/dev/null
  ask "¿Hecho? (s/n)"
  if [ "$REPLY" = "s" ] || [ "$REPLY" = "S" ]; then
    env_set APPLE_APP_ID_PUSH yes
    ok "App ID registrado"
  else
    bad "App ID pendiente"
  fi
fi

# ---------------------------------------------------------------------------
step "3. Apple: clave APNs (.p8)"
P8="$(ls "$SECRETS"/apns/AuthKey_*.p8 2>/dev/null | head -1)"
if [ -z "$P8" ] && [ $CHECK_ONLY = 0 ]; then
  CANDIDATE="$(ls -t "$HOME"/Downloads/AuthKey_*.p8 2>/dev/null | head -1)"
  if [ -z "$CANDIDATE" ]; then
    info "Abre: https://developer.apple.com/account/resources/authkeys/add"
    info "  1. Key Name: FamilyMesh Push"
    info "  2. Marca 'Apple Push Notifications service (APNs)'"
    info "     Si pide entorno, elige 'Sandbox & Production'"
    info "  3. Continuar → Registrar → Descargar"
    info "  ⚠️  Apple solo deja descargarla UNA vez. Este asistente la guarda en secrets/."
    open "https://developer.apple.com/account/resources/authkeys/add" 2>/dev/null
    ask "Pulsa Intro cuando la hayas descargado..."
    CANDIDATE="$(ls -t "$HOME"/Downloads/AuthKey_*.p8 2>/dev/null | head -1)"
    if [ -z "$CANDIDATE" ]; then
      ask "No la encuentro en Descargas. Arrastra aquí el archivo .p8 y pulsa Intro:"
      CANDIDATE="$(echo "$REPLY" | sed -e "s/^'//" -e "s/'$//" -e 's/\\ / /g')"
    fi
  fi
  if [ -n "$CANDIDATE" ] && [ -f "$CANDIDATE" ]; then
    cp "$CANDIDATE" "$SECRETS/apns/"
    P8="$SECRETS/apns/$(basename "$CANDIDATE")"
    chmod 600 "$P8"
    info "Guardada en secrets/apns/. Ya puedes borrar la copia de Descargas."
  fi
fi
if [ -n "$P8" ] && grep -q "BEGIN PRIVATE KEY" "$P8"; then
  KEY_ID="$(basename "$P8" .p8 | sed 's/^AuthKey_//')"
  ok "Clave APNs (Key ID $KEY_ID)"
  if [ $CHECK_ONLY = 0 ]; then
    env_set APNS_KEY_ID "$KEY_ID"
    env_set APNS_KEY_PATH "secrets/apns/$(basename "$P8")"
  fi
else
  bad "Falta la clave APNs (.p8) o no es válida"
fi

# ---------------------------------------------------------------------------
step "4. Firebase: sesión y proyecto"
if ! command -v firebase >/dev/null 2>&1; then
  bad "Sin Firebase CLI no se puede continuar este paso"
else
  if ! firebase projects:list --json >/dev/null 2>&1; then
    if [ $CHECK_ONLY = 0 ]; then
      info "Inicia sesión con tu cuenta de Google (se abrirá el navegador)."
      firebase login
    fi
  fi
  if firebase projects:list --json >/dev/null 2>&1; then
    ok "Sesión de Firebase iniciada"
    PROJECT_ID="$(env_get FCM_PROJECT_ID)"
    if [ -z "$PROJECT_ID" ]; then
      PROJECT_ID="familymesh-$(echo "${TEAM_ID:-app}" | tr '[:upper:]' '[:lower:]')"
    fi
    PROJECTS_JSON="$(mktemp)"
    firebase projects:list --json > "$PROJECTS_JSON" 2>/dev/null
    EXISTS="$(node -e 'const o=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write((o.result||[]).some(p=>p.projectId===process.argv[2])?"1":"0")' "$PROJECTS_JSON" "$PROJECT_ID")"
    rm -f "$PROJECTS_JSON"
    if [ "$EXISTS" != "1" ] && [ $CHECK_ONLY = 0 ]; then
      info "Creando el proyecto Firebase '$PROJECT_ID'..."
      if firebase projects:create "$PROJECT_ID" --display-name "FamilyMesh" >/dev/null 2>&1; then
        EXISTS=1
      else
        info "No se pudo crear '$PROJECT_ID' (el nombre puede estar ocupado)."
        ask "Escribe otro identificador (minúsculas, números y guiones):"
        PROJECT_ID="$REPLY"
        firebase projects:create "$PROJECT_ID" --display-name "FamilyMesh" >/dev/null 2>&1 && EXISTS=1
      fi
    fi
    if [ "$EXISTS" = "1" ]; then
      ok "Proyecto Firebase: $PROJECT_ID"
      [ $CHECK_ONLY = 0 ] && env_set FCM_PROJECT_ID "$PROJECT_ID"
    else
      bad "Proyecto Firebase '$PROJECT_ID' no existe"
      PROJECT_ID=""
    fi
  else
    bad "No hay sesión de Firebase (firebase login)"
    PROJECT_ID=""
  fi

  # -------------------------------------------------------------------------
  step "5. Firebase: app Android de FamilyMesh"
  if [ -n "${PROJECT_ID:-}" ]; then
    APPS_JSON="$(mktemp)"
    firebase apps:list ANDROID --project "$PROJECT_ID" --json > "$APPS_JSON" 2>/dev/null
    APP_ID="$(node -e 'try{const o=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const a=(o.result||[]).find(x=>x.packageName===process.argv[2]);if(a)process.stdout.write(a.appId)}catch(e){}' "$APPS_JSON" "$FAMILY_ANDROID_PACKAGE")"
    rm -f "$APPS_JSON"
    if [ -z "$APP_ID" ] && [ $CHECK_ONLY = 0 ]; then
      info "Registrando la app Android $FAMILY_ANDROID_PACKAGE..."
      firebase apps:create ANDROID "FamilyMesh" --package-name "$FAMILY_ANDROID_PACKAGE" --project "$PROJECT_ID" >/dev/null 2>&1
      APPS_JSON="$(mktemp)"
      firebase apps:list ANDROID --project "$PROJECT_ID" --json > "$APPS_JSON" 2>/dev/null
      APP_ID="$(node -e 'try{const o=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const a=(o.result||[]).find(x=>x.packageName===process.argv[2]);if(a)process.stdout.write(a.appId)}catch(e){}' "$APPS_JSON" "$FAMILY_ANDROID_PACKAGE")"
      rm -f "$APPS_JSON"
    fi
    if [ -n "$APP_ID" ]; then
      ok "App Android registrada"
      if [ ! -f "$SECRETS/google-services.json" ] && [ $CHECK_ONLY = 0 ]; then
        firebase apps:sdkconfig ANDROID "$APP_ID" --project "$PROJECT_ID" --out "$SECRETS/google-services.json" >/dev/null 2>&1
      fi
      if [ "$(json_field "$SECRETS/google-services.json" project_info.project_id)" = "$PROJECT_ID" ]; then
        ok "google-services.json descargado (se copiará a la app en la Fase 4)"
      else
        bad "Falta secrets/google-services.json"
      fi
    else
      bad "App Android $FAMILY_ANDROID_PACKAGE no registrada en Firebase"
    fi
  else
    bad "Requiere el proyecto Firebase del paso 4"
  fi

  # -------------------------------------------------------------------------
  step "6. Firebase: credencial de servicio para el relé (FCM)"
  SA="$SECRETS/fcm-service-account.json"
  if [ ! -f "$SA" ] && [ -n "${PROJECT_ID:-}" ] && [ $CHECK_ONLY = 0 ]; then
    CANDIDATE="$(ls -t "$HOME"/Downloads/"$PROJECT_ID"-firebase-adminsdk-*.json 2>/dev/null | head -1)"
    if [ -z "$CANDIDATE" ]; then
      URL="https://console.firebase.google.com/project/$PROJECT_ID/settings/serviceaccounts/adminsdk"
      info "Abre: $URL"
      info "  Pulsa 'Generar nueva clave privada' → 'Generar clave' (se descarga un .json)"
      open "$URL" 2>/dev/null
      ask "Pulsa Intro cuando se haya descargado..."
      CANDIDATE="$(ls -t "$HOME"/Downloads/"$PROJECT_ID"-firebase-adminsdk-*.json 2>/dev/null | head -1)"
    fi
    if [ -n "$CANDIDATE" ] && [ -f "$CANDIDATE" ]; then
      cp "$CANDIDATE" "$SA"
      chmod 600 "$SA"
      info "Guardada en secrets/. Borra la copia de Descargas: es una credencial."
    fi
  fi
  if [ -f "$SA" ] && [ "$(json_field "$SA" type)" = "service_account" ] \
     && { [ -z "${PROJECT_ID:-}" ] || [ "$(json_field "$SA" project_id)" = "$PROJECT_ID" ]; }; then
    ok "Credencial de servicio FCM"
    [ $CHECK_ONLY = 0 ] && env_set FCM_SERVICE_ACCOUNT_PATH "secrets/fcm-service-account.json"
  else
    bad "Falta secrets/fcm-service-account.json o no corresponde al proyecto"
  fi
fi

# ---------------------------------------------------------------------------
step "7. Relé"
if [ -n "$(env_get RELAY_ADMIN_TOKEN)" ]; then
  ok "Token de administración del relé generado"
elif [ $CHECK_ONLY = 0 ]; then
  env_set RELAY_ADMIN_TOKEN "$(openssl rand -hex 32)"
  ok "Token de administración del relé generado"
else
  bad "Falta el token de administración del relé"
fi
if [ -n "$(env_get RELAY_URL)" ]; then
  ok "URL pública del relé: $(env_get RELAY_URL)"
else
  info "Pendiente (Fase 4): contratar el servidor y añadir RELAY_URL a secrets/relay.env"
fi

# ---------------------------------------------------------------------------
printf '\n'
if [ "$MISSING" -eq 0 ]; then
  printf '\033[32m\033[1mTodo listo.\033[0m La configuración está en secrets/relay.env\n'
  exit 0
fi
printf '\033[33m\033[1mFaltan %d puntos.\033[0m Ejecuta tools/publisher/setup.sh (sin --check) para completarlos.\n' "$MISSING"
exit 1
