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
   brillo e indicador. Canal de sistema: el de siempre (4 → status `0xB3`).
3. **Instalación** (en este norns de escritorio, el dust es `~/Documents/Grey Area`,
   symlinkeado desde `~/Library/GreyArea/we/dust`):
   ```
   ~/Documents/Grey Area/code/mft_arc/                 <- mod (lib/ es lo que carga)
   ~/Documents/Grey Area/code/mft_arc_test/mft_arc_test.lua   <- script de prueba
   ```
   Los mods se cargan **solo al arrancar** (`lua/core/startup.lua:125`, `mods.load(..., true)`),
   así que después de copiarlo hay que reiniciar: `SYSTEM > RESTART` (o cerrar y abrir la app).
   `mft_arc` ya está en `data/system.mods`; si en `SYSTEM > MODS` aparece con `-`, girar el
   encoder 3 a la derecha para habilitarlo (eso solo escribe la lista: el load es al arrancar).
4. Comprobar que se copió entero, desde una terminal:
   ```
   cd "~/Documents/Grey Area/code/mft_arc" && lua test/run.lua    # 662 passed, 0 failed
   ```
   (cualquier `lua` 5.3 vale; si no hay, basta con ver que existe `lib/mod.lua`).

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

**Esperado**: cada knob enciende **un** marcador que lo identifica (knob 1 en las 7:30, knob
16 justo antes, en orden) y una barra que crece en el sentido de las agujas al girar; girar
el knob 5 no toca el 1. Pulsar el knob 1 de una fila tiñe de brillante la fila entera (la
tecla del arc llega como `key`). La pantalla de la norns nombra el último evento
(`arc d ring r ±n` / `KEY arc d n=1`).

Después: **ENC 1** (test de CPU) y **ENC 2** (10 s de memoria, con dibujo moviéndose).

**Reportar (≤10 líneas)**: ¿están los 16 marcadores y en el orden correcto? ¿la barra sigue
el giro sin saltos? ¿llega la tecla en las 4 filas? Copiar de maiden las dos líneas
`mft_arc ENC1 ...` y `mft_arc ENC2 ...` (ms/tick, % de frame, KB, KB/s y FLAT/GROWING).

## 3. A/B a ojo, con la config en vivo

Sin menú todavía (Phase 4), la config se cambia desde maiden. Para cada par, mirar el MFT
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
tres filas oscuras: es correcto.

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

