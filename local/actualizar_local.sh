#!/bin/bash
# Obtiene y publica los precios del PVPC desde esta máquina, como refuerzo del
# workflow «Actualizar precios» de GitHub Actions, cuyas ejecuciones programadas
# se retrasan horas o se pierden. Aplica la misma lógica que su paso «Decidir»:
#
# 1. Trae lo último de nucleo (código) y de datos (lo ya publicado).
# 2. Decide en hora peninsular según lo que ya hay en datos:
#    - falta el día en curso            → genera y exige hoy;
#    - desde las 20:00 y falta mañana   → genera (y desde las 23:50 lo exige);
#    - en otro caso                     → termina sin hacer nada.
# 3. Si hay ficheros nuevos o cambiados, hace commit «PVPC <días>» y push.
#
# Termina con código distinto de cero si falta un día exigido o hay errores.
#
# Variables opcionales:
#   DATOS    clon del repositorio datos (por defecto, hermano de este repositorio)
#   TESTIGO  token de e·sios; si no está, se lee de ~/.config/pvpc/testigo
#   EXIGIR_MANANA_DESDE  hora (HHMM) desde la que se exige mañana (por defecto 2350)
set -euo pipefail

NUCLEO=$(cd "$(dirname "$0")/.." && pwd)
DATOS=${DATOS:-$(dirname "$NUCLEO")/datos}
EXIGIR_MANANA_DESDE=${EXIGIR_MANANA_DESDE:-2350}
export TZ=Europe/Madrid

registro() { echo "$(date '+%F %T') $*"; }

# Evita dos ejecuciones simultáneas (por ejemplo, si una consulta se alarga).
CACHE=${XDG_CACHE_HOME:-$HOME/.cache}/pvpc
mkdir -p "$CACHE"
exec 9> "$CACHE/bloqueo"
if ! flock -n 9; then
    registro "Ya hay una actualización en curso; se omite esta."
    exit 0
fi

# Código: si no se puede actualizar (cambios locales que chocan), se sigue con el que hay.
git -C "$NUCLEO" pull -q --ff-only || registro "AVISO: no se pudo actualizar nucleo; se usa el código local."

# Datos: sólo se trabaja sobre un clon limpio, para no mezclar cambios manuales en el commit.
if [ -n "$(git -C "$DATOS" status --porcelain)" ]; then
    registro "ERROR: $DATOS tiene cambios sin confirmar; no se hace nada."
    exit 1
fi
git -C "$DATOS" pull -q --ff-only

hora=$(date +%H%M)
hoy=$(date +%F)
manana=$(date -d "$hoy 12:00 +1 day" +%F)
publicado() { [ -f "$DATOS/docs/v1/${1:0:4}/${1:5:2}/$1.json" ]; }

exigir=()
if ! publicado "$hoy"; then
    registro "Falta el día en curso ($hoy)."
    exigir=(--exigir-hoy)
elif [ "$hora" -ge 2000 ] && ! publicado "$manana"; then
    registro "Son las $hora y falta mañana ($manana)."
    [ "$hora" -ge "$EXIGIR_MANANA_DESDE" ] && exigir=(--exigir-manana)
else
    registro "Hoy ya está publicado y mañana no toca o ya está; nada que hacer."
    exit 0
fi

if [ -z "${TESTIGO:-}" ] && [ -r "$HOME/.config/pvpc/testigo" ]; then
    TESTIGO=$(< "$HOME/.config/pvpc/testigo")
fi
export TESTIGO=${TESTIGO:-}

# Sin dependencias externas: basta el Python del sistema, salvo que exista un .venv.
python=python3
[ -x "$NUCLEO/.venv/bin/python" ] && python="$NUCLEO/.venv/bin/python"

estado=0
(cd "$NUCLEO" && "$python" -m pvpc --salida "$DATOS/docs" "${exigir[@]}") || estado=$?

cd "$DATOS"
git add -A docs
if git diff --cached --quiet; then
    registro "Sin cambios que publicar."
    exit $estado
fi
dias=$(git diff --cached --name-only -- 'docs/v1/*/*/*.json' | xargs -rn1 basename | sed 's/\.json$//' | paste -sd ' ')
git commit -q -m "PVPC ${dias:-índice}"
if ! git push -q; then
    # Normalmente porque GitHub Actions ha publicado entre medias: se descarta el commit
    # local (sólo contiene lo generado aquí) y la próxima ejecución vuelve a decidir.
    registro "ERROR: falló el push; se descarta el commit local y se reintentará."
    git reset -q --hard '@{u}'
    exit 1
fi
registro "Publicado: ${dias:-índice}"
exit $estado
