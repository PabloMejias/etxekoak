#!/bin/bash
# Asistente de configuración ÚNICA del publicador de Etxekoak.
#
# Deja listo todo lo que el relé necesita para enviar avisos:
#   - Clave APNs de Apple (.p8) para los iPhone (avisos sin contenido)
#   - Dirección del servidor ntfy, el distribuidor UnifiedPush por defecto de los Android
#     (sin Google: el relé publica el aviso sin contenido en el endpoint de UnifiedPush)
#   - secrets/relay.env con la configuración del relé (URL pública y token de administración)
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
printf '\033[1mEtxekoak · Configuración del publicador%s\033[0m\n' "$([ $CHECK_ONLY = 1 ] && echo ' (solo comprobación)')"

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
for tool in flutter dart xcodebuild; do
  if command -v "$tool" >/dev/null 2>&1; then ok "$tool"; else bad "$tool no está instalado"; fi
done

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
  info "  2. Description: Etxekoak · Bundle ID (Explicit): $FAMILY_BUNDLE_ID"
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
    info "  1. Key Name: Etxekoak Push"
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
step "4. Avisos sin Google: servidor ntfy (UnifiedPush)"
NTFY_URL="$(env_get NTFY_URL)"
if [ -n "$NTFY_URL" ]; then
  ok "Servidor ntfy: $NTFY_URL"
elif [ $CHECK_ONLY = 1 ]; then
  bad "Falta NTFY_URL en secrets/relay.env (servidor ntfy para los avisos de Android)"
else
  info "iPhone: los avisos salen del relé por APNs, sin contenido."
  info "Android: sin Google. La app pide un endpoint a un distribuidor"
  info "UnifiedPush y el relé publica ahí el aviso. El distribuidor por defecto del"
  info "proyecto es una instancia propia de ntfy (ver PLAN_MAESTRO.md, sección 2.6)."
  ask "Dirección del servidor ntfy (por ejemplo https://ntfy.tudominio.es):"
  NTFY_URL="$(printf '%s' "$REPLY" | tr -d '[:space:]' | sed -E 's#/+$##')"
  if [ -z "$NTFY_URL" ]; then
    NTFY_URL="https://ntfy.sh"
    info "Sin dirección propia se usa el servidor público $NTFY_URL."
    info "Sirve para probar, pero no para las familias: monta el tuyo antes del piloto."
  elif ! printf '%s' "$NTFY_URL" | grep -qE '^https?://'; then
    NTFY_URL="https://$NTFY_URL"
    info "Sin esquema: se asume HTTPS ($NTFY_URL)."
  fi
  env_set NTFY_URL "$NTFY_URL"
  ok "Servidor ntfy: $NTFY_URL"
fi

# ---------------------------------------------------------------------------
step "5. Relé"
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
