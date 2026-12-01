# Guion de prueba en la norns (F2)

Todo lo que sigue es lo único que el host no puede demostrar. Cada paso lleva el resultado
esperado y la línea que hay que reportar. Si algo falla, lo primero es `m.status()` en maiden.

## Antes de empezar

1. **Firmware**: el MFT tiene que llevar `mft-arc-fw` @ `aa83296` (F1.5 = ring-frame +
   keepalive), `build/dist/mft-447e4e0-ring-frame-keepalive.hex`. Si los anillos sólo saben
   mostrar un punto/barra y no un dibujo por LED, el parche no está: el mod hará el fallback
   de posición (`out_mode = "position"`) y hay que volver a flashear.
2. **Midi Fighter Utility**: `Sleep = 1 min` (campo 36 = 1; comprobable con
   `tools/probe/p12c_config.py`). El resto de ajustes dan igual: el mod fija su propio color,
   brillo e indicador (y se cambian en `PARAMETERS > MOD - MFT ARC`, ver paso 0b). Canal de
   sistema: el de siempre (4 → status `0xB3`).
3. **Instalación** (en este norns de escritorio, el dust es `~/Documents/Grey Area`,
   symlinkeado desde `~/Library/GreyArea/we/dust`):
   ```
   ./tools/install.sh        # desde el repo; copia lib/, test/, docs/ y el script de prueba
   ```
   ```
   ~/Documents/Grey Area/code/mft_arc/                 <- mod (lib/ es lo que carga)
   ~/Documents/Grey Area/code/mft_arc_test/mft_arc_test.lua   <- script de prueba
   ```
   El instalador **borra** `code/mft_arc/scripts` y `code/mft_arc/tools` de copias viejas: el
   selector de scripts (`lua/core/menu/select.lua:62`) lista todo `*.lua` bajo `dust/code`
   menos lo que esté en `lib|data|crow|test|docs`, así que esas dos carpetas salían como dos
   "scripts" de más que no hacían nada. Tras instalarlo, `SYSTEM > SELECT` debe enseñar **un
   solo** script nuevo: `mft_arc_test`.
   Los mods se cargan **solo al arrancar** (`lua/core/startup.lua:125`, `mods.load(..., true)`),
   así que después de copiarlo hay que reiniciar: `SYSTEM > RESTART` (o cerrar y abrir la app).
   `mft_arc` ya está en `data/system.mods`; si en `SYSTEM > MODS` aparece con `-`, girar el
   encoder 3 a la derecha para habilitarlo (eso solo escribe la lista: el load es al arrancar).
4. Comprobar que se copió entero, desde una terminal:
   ```
   cd "~/Documents/Grey Area/code/mft_arc" && lua test/run.lua    # 3491 passed, 0 failed
   ```
   (cualquier `lua` 5.3 vale; si no hay, basta con ver que existe `lib/mod.lua`).

---

## 0. Que el mod está vivo (antes de mirar los anillos)

Con el mod cargado, maiden tiene que decir, sin que ningún script lo pida:

```
loading mod: mft_arc (mft_arc/lib/mod)
mft_arc: 4 virtual arcs, 4 wired to vports
mft_arc: arc 1 on row 4, settings in PARAMETERS > MOD - MFT ARC
```

Y en `SYSTEM > DEVICES > ARC` aparecen **`MFTARC 1`..`MFTARC 4`** (son los cuatro arcos de
mentira; se asignan solos a los vports libres, por eso no hay que hacer nada ahí, y un arc de
verdad conserva su vport si ya estaba asignado). El nombre no contiene la cadena `arc <n>` a
propósito: hay scripts que la buscan para detectar un arc 2011 de dos anillos (NDLS:
`string.match(a.device.name, 'arc 2')`), y con el nombre viejo `mft_arc 2 virtual` el mod
respondía que sí.

Si en lugar de eso no hay nada de nada:

| síntoma | qué significa |
| --- | --- |
| no sale la línea `loading mod: mft_arc` | el mod no está cargado: falta el reinicio, o `SYSTEM > MODS` tiene `mft_arc` en `-` |
| `mft_arc: WARNING no virtual arcs` | norns sin `_norns.arc.add` (o el mod cargado antes que el core) |
| sale `4 virtual arcs ... 0 wired` | los cuatro vports los ocupan arcs reales: desconéctalos o cambia `arc_id_base` |
| no sale `MFTARC` en DEVICES > ARC | el mod cargó por otra copia del repo: mira quién escribe la línea de arriba |
| el MFT sigue en su banco, `arcs=4/4` | el device no coincide: `m.status()` dice `no device` o un nombre que no tiene "twister" |

`m.status()` (en maiden) resume todo en una línea:
`mft_arc: Midi Fighter Twister | native=true | arcs=4/4 | arc1=row4 up | 0 events | 7 msgs | 0 rings pending | cfg=loaded /home/we/dust/data/mft_arc/mft_arc.conf`.
`arcs=wired/registered` es el número que importa: **si el segundo no es 4, no hay arcos; si el
primero no es 4, ningún script puede alcanzarlos**. `arc1=rowN up|down` dice en qué fila está
el arco 1 y hacia dónde siguen los demás. `cfg=` dice de dónde salieron los ajustes (`loaded`
o `defaults`) y el path exacto del fichero; si la última escritura falló, la línea termina en
`write failed: <motivo>`.

## 0b. El menú de ajustes (`PARAMETERS > MOD - MFT ARC`)

Al final de la lista de parámetros hay un grupo `MOD - MFT ARC` con 28 entradas (25 ajustes +
3 acciones). Comprobación mínima, sin tocar nada más:

1. `PARAMETERS` → bajar hasta `MOD - MFT ARC` → `arc 1 on row` tiene que valer **4** y
   `next arc goes` **up** (arco 1 en la fila de abajo, arco 4 arriba).
2. Girar `arc 1 on row` a 1: los cuatro arcos cambian de fila **al instante**, y el reparto
   sigue teniendo sentido (`next arc goes` = `up` → arco 1 arriba, 2 debajo, ...). Volver a 4.
3. **Color y brillo por fila**: `arc 1 colour`..`arc 4 colour` son independientes. Poner
   `arc 1 colour` = `red` y `arc 4 colour` = `blue`: **solo** cambian esas dos filas de LEDs de
   knob, las otras dos siguen blancas. Poner `arc 2 colour` = `off`: esa fila se queda sin LED
   de knob (solo el anillo). Volver las cuatro a `white`.
4. **Brillo por fila**: `arc 1 led brightness` a 0 apaga **solo** el LED de knob de la fila 1
   (el anillo se sigue viendo igual). A 40 queda tenue. Volver a 127.
5. **Curvas**: con `mft_arc_test`, girar un knob para dejar una barra fija a media altura y
   cambiar `led curve` recorriendo la lista. Tiene que **verse** el cambio. Referencia (nivel
   que sale a valor de arc 0.25 / 0.5 / 0.75): `gamma` 6/28/67 (por defecto, la que ya tenías),
   `exp hard` 4/15/45 (la más oscura), `linear` 32/64/95, `antilog` 60/95/115 (casi todo
   encendido), `sigmoid` 20/64/107 y `contrast` 14/64/113 (las dos en S). Volver a `gamma`.
6. `arc key from`: probar `first knob`, `second knob`, `third knob`, `fourth knob`, `all knobs`
   y `sides`; en cada uno, solo el/los botones que tocan deben mandar la tecla del arc.
7. Con `+ save settings`, maiden dice `mft_arc: settings saved to .../data/mft_arc/`. Sin
   pulsarlo, el archivo se escribe solo 1,5 s después del último giro.
8. Cambiar `arc 1 on row` a 1 y **cambiar de script** (SELECT → cualquier otro y volver): el
   valor tiene que seguir en 1 (el grupo se reconstruye en `script_post_init` con el valor que
   el mod está usando de verdad). Volver a 4.
9. **Persistencia** (esto es lo que hace que el mod arranque como lo dejaste): girar un
   parámetro cualquiera, esperar 2 s sin tocar nada y ejecutar `+ print status`: la línea tiene
   que terminar en `cfg=loaded /home/we/dust/data/mft_arc/mft_arc.conf`. Apagar y encender el
   norns (`SYSTEM > RESTART` basta): el valor sigue ahí y la línea dice `loaded`. Si dice
   `defaults` o `write failed: ...`, ese es el motivo exacto (el directorio no existía y no se
   pudo crear, la tarjeta está llena, ...). **No hace falta `+ save settings`**: el fichero se
   escribe solo 1,5 s después del último giro, y también en `SYSTEM > SLEEP`
   (`hook.system_pre_shutdown`, el hook que monome documenta para ese momento).
10. **Dormir y volver**: `SYSTEM > SLEEP`, esperar a que se apague, encender. Sin tocar nada, los
    anillos vuelven a mostrar lo que estaban mostrando (el mod se re-arma y repinta los 16
    anillos desde `hook.system_post_startup`; no depende de que algún valor cambie).
11. **Modulación desde fuera** (el caso que parecía "el arc no se refresca"): en `PARAMETERS`,
   mapear dos parámetros del script a dos CC del 16n (`K3` sobre el parámetro → `map`), por
   ejemplo los que dibujan los anillos 1 y 2. Mover el 16n **sin tocar el MFT**: los dos anillos
   tienen que seguirlo. Si sólo responde el que no es `gain` (en NDLS el anillo 1 es `gain` y el
   2 `cut`), el script está pidiendo el redibujo a medias: el mod ya marca `crops.dirty.arc` en
   cada cambio de parámetro, así que con el mod cargado **los dos** deben seguir.

Si el grupo no aparece: `params:clear()` de `script.clear()` (`lua/core/script.lua:108`) se
lleva los parámetros de cualquier mod en cada cambio de script; el mod los vuelve a añadir
desde `hook.script_post_init`. Si en maiden sale `invalid paramset index: mft_arc_...` es que
alguien leyó un parámetro antes de añadirlo (eso es un bug de otro mod, no de este).

Un cambio de script desconecta medio norns (`script.lua` mata el clock y anula `dev.event` en
todos los devices), así que el mod se re-arma desde `hook.script_post_init`; la prueba es que
`MFT_ARC` sigue en DEVICES > ARC y `m.status()` sigue diciendo `arcs=4/4` después de cambiar
de script dos o tres veces.


---

## 1. Activar el mod con el MFT conectado

Encender la norns con el MFT conectado, activar `mft_arc` en `SYSTEM > MODS`.

**Esperado**: el MFT sale de su banco (los anillos pasan a mandar el mod), *sin* parpadeo a
negro; si el script activo no dibuja nada, los 16 anillos quedan apagados a propósito (es un
arc sin LEDs encendidos, no un fallo). Desactivar el mod devuelve el panel a los bancos.
Apagar la norns: el MFT se reinicia al perder la alimentación por USB y vuelve a su banco.

**Reportar (≤10 líneas)**: ¿parpadeó a negro al activar? ¿qué muestran los anillos con un
script que no dibuja (p. ej. `awake`)? ¿vuelve el banco al desactivar el mod? ¿y al apagar?

## 2. `mft_arc_test`: knobs, marcadores, barra, tecla y los dos números

Seleccionar el script `mft_arc_test`. Girar los 16 knobs; pulsar el primer knob de cada fila.

**Esperado**: cada knob enciende **un** marcador fijo que lo identifica (el del arco 1 ring 1
cae cerca de las 7:30 y siguen uno por knob hasta el arco 4 ring 4, justo antes) y una barra
que crece en el sentido de las agujas al girar; girar un knob no toca a los demás. El marcador
no se mueve: lo que se mueve es la barra, y esa es toda la imagen (si un script "hace cosas
distintas según la posición", es que la barra está enseñando el valor de ese knob). Pulsar un
knob tiñe de brillante toda su fila (la tecla del arc llega como `key`). La pantalla de la
norns enseña la fila de cada arco (`a1..a4 rows 4 3 2 1 up` con el defecto) y el último evento
(`a2 r1 = 17/64` / `KEY arc 1 n=1 z=1`); al arrancar, maiden imprime las mismas tres líneas de
ayuda.

Después: **ENC 1** (test de CPU) y **ENC 2** (10 s de memoria, con dibujo moviéndose).

**Reportar (≤10 líneas)**: ¿están los 16 marcadores y en el orden correcto? ¿la barra sigue
el giro sin saltos? ¿llega la tecla en las 4 filas? Copiar de maiden las dos líneas
`mft_arc ENC1 ...` y `mft_arc ENC2 ...` (ms/tick, % de frame, KB, KB/s y FLAT/GROWING).

## 3. A/B a ojo, con la config en vivo

Desde `PARAMETERS > MOD - MFT ARC` (paso 0b), no desde maiden. Para cada par, mirar el MFT
unos segundos con `mft_arc_test` girando un knob lento, y volver atrás:

```
m = require("mft_arc/lib/mod"); c = m.state().cfg
c.kernel = "cosine"; m.set_config(nil, c)     -- y luego "linear"
c.tail_deg = 80;     m.set_config(nil, c)     -- cometa; y luego 0
c.dither = true;     m.set_config(nil, c)     -- y luego false
```

`require` y no `include`: norns carga los mods con `require` (`mods.lua`), así que `require`
devuelve **la misma instancia** con su estado vivo; `include` ejecutaría el fichero otra vez
y daría un módulo vacío (`state()` = nil), con lo que `set_config` no haría nada.

Para el dither, mejor con contenido real de gradiente: `silos` o `mangl`.

**Esperado**: `cosine` deja los bordes del segmento más marcados (el LED vecino recibe la
mitad); `tail_deg = 80` deja una cola de ~3 LEDs detrás del movimiento; `dither` no debe
verse como parpadeo a 60 Hz, sólo como un escalón más fino en los niveles bajos.

**Reportar (≤10 líneas)**: preferencia en cada par (linear/cosine, 0/80, off/on) y si el
dither parpadea. Si algo se queda "pegado" al cambiarlo, decir en qué combinación.

## 4. Scripts reales

Uno por uno, con `map = "compress"` y `seam = "south"` (el defecto): `mangl` (dibuja en los
estilos E y F), `easygrain` (E y A), `silos` y `gridofpoints` (C), `ribbons` (D).

**Esperado**: se reconoce lo que el script dibuja (una barra donde hay una barra, un punto
donde hay un punto, un arco de nivel donde hay un arco) y el giro responde 1:1 con el giro
físico, sin saltos ni zonas muertas. Un script que sólo usa `arc.connect(1)` deja las otras
tres filas oscuras y dibuja en la **de abajo** (arco 1 = fila 4 por defecto): es correcto.

**Reportar (≤10 líneas, 1–2 por script)**: ¿se entiende lo que dibuja? ¿los deltas se
sienten bien? ¿algún script dibuja "al revés" o con el hueco en el sitio equivocado (sería
`seam`)?

## 5. Cambiar de script cinco veces seguidas

Con `mft_arc_test` dibujando (una barra puesta), ir a `SELECT >` y cambiar de script cinco
veces, volviendo a uno que dibuje al terminar.

**Esperado**: ningún parpadeo a negro entre scripts. `Arc.cleanup()` manda `all(0)`, pero el
mod retrasa el borrado `blank_delay = 0.25 s` y el `init()` del script siguiente lo cancela.
Sí es correcto que el panel quede oscuro si el script nuevo no dibuja nada.

**Reportar (≤10 líneas)**: ¿cuántos de los cinco cambios parpadearon? ¿el dibujo del script
nuevo aparece en el primer segundo?


## 6. Desenchufar y reenchufar el MFT con el mod activo

Con un script dibujando, sacar el USB del MFT, esperar 5 s, volver a enchufarlo.

**Esperado**: al desenchufar no pasa nada (el mod deja de mandar; el script sigue corriendo),
y 5 s después no hay errores en maiden. Al reenchufar, el mod lo reconoce por nombre
(`Midi.add`), entra en native, reconfigura y repinta **el dibujo actual** en ~1 s, sin tocar
el script.

**Reportar (≤10 líneas)**: ¿se repintó solo? ¿en cuánto tiempo? ¿algún error en maiden? ¿el
handler de `midi.connect` del script siguió funcionando?

## 7. Sleep y keepalive

Con `Sleep = 1 min` en el utility, dejar el MFT quieto y **sin girar nada**: el keepalive
manda el mismo frame cada 5 s y el panel debe quedarse despierto indefinidamente (los
anillos se ven; el "rainbow" RGB del sleep es del RGB, no de los anillos).

Luego cortar el tráfico: `SYSTEM > MODS` y desactivar el mod (o terminar el script y dejar la
norns en el menú).

**Esperado**: desactivando el mod se manda `leave` y el panel vuelve a los bancos al momento;
con el mod desactivado el MFT se duerme al cabo de ~1 min (anillos a oscuras, RGB en olas).
Reactivar el mod lo despierta y repinta.

Opcional, para ver la parada por inactividad del propio mod (por defecto nunca se para):
```
m = require("mft_arc/lib/mod"); c = m.state().cfg
c.idle_minutes = 1; m.set_config(nil, c)
```
**Esperado**: un minuto después del último cambio, el keepalive se para (`m.status()` dice
`keepalive idle-off`) y el panel se duerme; girar un knob lo despierta y lo reactiva.

**Reportar (≤10 líneas)**: ¿aguantó despierto con el keepalive? ¿cuánto tardó en dormirse
tras cortar el tráfico? ¿despertó y repintó al reactivar? ¿funcionó `idle_minutes`?

---

## Si algo va mal

- `m.status()` en maiden: dispositivo, `native`, eventos, mensajes, anillos pendientes,
  `keepalive idle-off`.
- ENC 1 y ENC 2 del script de prueba (las líneas `mft_arc ENC1/ENC2` de maiden).
- Si los anillos no hacen nada: comprobar firmware (paso 0), `out_mode` en
  `~/dust/data/mft_arc/mft_arc.conf` y que el nombre del dispositivo contenga "twister"
  (`match_name`).

