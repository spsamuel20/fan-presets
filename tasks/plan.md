# Implementation Plan: fan-presets

Spec: ../SPEC.md (aprobado 2026-11-13). Tareas: tasks/todo.md.

## Overview
Agregar presets de ventiladores (porcentaje del rango por ventilador) al modulo Sensores de Stats,
elegibles desde el popup de la barra de menu, con salvaguarda termica (sube al maximo) y fail-safe
(vuelve a Automatico al salir, dormir o perder lectura). El resto de Stats queda intacto.

## Architecture Decisions
- Logica pura en Modules/Sensors/presets.swift (sin AppKit): modelo, JSON, porcentaje->RPM con recorte, decision de salvaguarda. Se prueba sin hardware.
- La app solo habla con el helper por la API que ya existe en Kit (SMCHelper.shared: setFanMode, setFanSpeed, resetFanControl). El protocolo XPC no cambia.
- Pruebas: se extiende Kit/scripts/run-smc-tests.py (ya compila Swift suelto con swiftc y fakes) para incluir Tests/Presets.swift. No se usa el target de Xcode Tests.
- Un slider manual movido con un preset activo deja el estado en "Manual"; si salta la salvaguarda, "Proteccion termica". Asi el popup nunca miente.

## Hallazgos del codigo que afectan el plan
- H1: el helper NO resetea ventiladores al cerrarse la conexion de la app (HelperConnectionState solo quita la conexion y se apaga si queda ocioso). El reset por crash (P1) exige tocar SMC/Helper/main.swift -> Ask first.
- H2: popup.swift (wakeListener) RE-APLICA la velocidad manual al despertar si "Save the fan speed" esta activo. Choca con el spec (dormir -> Automatico). Hay que ajustarlo para presets.
- H4: con "Synchronize fan's control", setSpeed publica syncFansControl y los demas ventiladores copian el valor; aplicar un preset no debe dispararlo (T4).
- H5 (revision del PR #1): la salvaguarda tambien vigila el slider manual; presets.swift no usa Store (el arnes no compila Kit); una sola formula porcentaje->RPM, reutilizada de popup.swift.
- H6 (T1): la app y el helper fijaban el equipo de firma de upstream (RP2S87B72W) y certificados Developer ID. Se cambio al equipo de Sam (T2UYT4U698) con requisito `anchor apple generic and identifier ... and certificate leaf[subject.OU] = T2UYT4U698`. La condicion original (`A or B and ...`) aceptaba cualquier certificado de Mac App Store sin mirar el equipo. Bundle ids sin cambio: no hacen falta perfiles.
- H7 (T1): el actualizador de Stats ("Silent" por defecto) instalaria la version oficial encima del fork. En el Mac de Sam se dejo `update-interval = Never`.
- H8 (T4): SMCHelper.setFanMode/setFanSpeed no confirmaban nada; se les agrego completion opcional (true solo si el helper responde). Los llamadores viejos no cambian. Presets se leen en popup.swift (no main.swift): ahi vive la fila y se relee en cada setup.
- H9 (T6): willTerminate devuelve el hardware a automatico pero deja fan_N_mode = 1 (forzado) en Store; al reabrir, la salvaguarda y el popup creen que hay control manual. T7 debe borrar ese estado al salir y al dormir.
- H10 (2026-12-09): presets que "no agarraban": cuando smc fallaba al desbloquear (Ftst) lo escribia en stdout y salia sin error; el helper solo mira stderr y lo daba por bueno, asi que la app marcaba el preset activo sin mover los ventiladores. Arreglo: setFanMode/setFanSpeed devuelven Bool y el CLI escribe el fallo en stderr; la app ya mostraba la alerta. Probado en el M4 Pro sin privilegios: antes stderr vacio, ahora "[ERROR]: fan 0 mode not set".
- H11 (2026-12-09): al reconstruir el popup (activar o quitar un sensor en ajustes) se borraba el preset activo y la Curva dejaba de seguir la temperatura. Ahora se conserva. "Personalizado" es un indicador (no se elige) y lleva tooltip.
- H12 (2026-12-09): editar el preset activo en ajustes no cambiaba los ventiladores hasta volver a elegirlo. Ahora se re-aplica al soltar el slider (FanPresets.reapply); renombrarlo lo mantiene activo.
- H13-H15 (2026-12-09): el editor redibujaba toda la seccion en cada cambio y el % no se movia al arrastrar; elegir un preset no avisaba mientras el helper desbloqueaba (3 s o mas) y los errores salian en ventana modal; la Curva aceptaba minimo por encima del maximo. Ahora: sliders en vivo que guardan al soltar sin redibujar, "Aplicando..." y error en linea en la fila del preset, y FanPresets.moveCurve deja 1 C entre minimo y maximo.
- H16 (2026-12-09): al cambiar de preset el menu mostraba "Personalizado" medio segundo (visto en una grabacion de Sam): apply publica fanManualControl, que borra el preset activo hasta que responde el helper. Ahora el preset elegido queda visible mientras se aplica y solo el resultado de la ultima eleccion cambia lo que se ve.
- H17 (2026-12-09): al cambiar de preset la fila seguia "saltando": "Aplicando..." salia aunque el cambio durara milisegundos, la etiqueta cambiaba de ancho y empujaba el boton, y cada fila de ventilador volvia a insertar su slider y redimensionaba el popup. Ahora "Aplicando..." solo aparece si tarda mas de 0.5 s, la etiqueta tiene ancho fijo y el slider solo se pone o se quita cuando cambia entre Automatico y manual.
- H18 (2026-12-09): las dos temperaturas de la barra son Hottest CPU (arriba) y Hottest GPU (abajo) y no se distinguian. Ahora llevan "CPU" y "GPU" delante y el tooltip dice el nombre completo.
- H19 (2026-12-09): cuando saltaba la salvaguarda termica el popup decia "Personalizado" en gris, igual que al mover un slider a mano. Ahora el menu muestra "Proteccion termica" o "Manual" como un item normal, solo mientras dura; elegirlo no hace nada. Decisiones de Sam D1-D3.
- C1 (2026-12-09): grafica de curva y tope (curveEditor.swift), desde un icono a la izquierda de VENTILADORES: se arrastran los dos puntos de la curva activa (o la primera con curva) y la linea de proteccion, recortada a 75-95 C (FanPresets.guardLimit, tambien en la salvaguarda).
- C2 (2026-12-09): curva de 2 a 6 puntos, suave y siempre creciente (PCHIP, FanCurve.points); los presets viejos start/max se leen como 2 puntos. Curva por defecto silenciosa (minimo hasta 70 C, 100% a 95 C). En la grafica: clic en la curva agrega un punto, arrastrar lo mueve, sacarlo lo borra; punto en vivo en L con la temperatura y el % real del ventilador mas rapido.
- H20 (2026-12-09): salvaguarda con tope 75-100 C (100 por defecto) que solo salta tras 10 s seguidos en o sobre el tope. Presets reordenables arrastrando en ajustes (lista propia, no NSTableView). El preset elegido se guarda (fan_active_preset) y se re-aplica al abrir. El desplegable del popup abre siempre hacia abajo.
- H22 (2026-12-31, decision de Sam): el preset elegido se mantiene siempre. Dormir lo borraba y al despertar quedaba Automatico (H2, T7). Ahora solo lo cambia un clic de Sam; al despertar, abrir, recuperar la lectura o terminar la proteccion se vuelve a el. Sin eleccion guardada: Curva.
- H21 (2026-12-09, D7-D8): tras saltar, si la temperatura queda 5 C bajo el tope 30 s, vuelve al preset anterior (o a Automatico). Elegir un preset durante la salvaguarda la anula hasta que la temperatura baje del tope.
- H3: Stats ya maneja willTerminate en Modules/Sensors/main.swift: punto de enganche para el fail-safe de salida.

## Task List (detalle en tasks/todo.md)

### Fase 1: Base y riesgo (fallar rapido)
- [x] T1: Spike del helper en macOS 27.2. Resultado 2026-11-13: build Debug firmado con Apple Development (equipo de Sam); Stats oficial a la Papelera y fork en /Applications; helper registrado con SMAppService sin EPERM y corriendo; conexion XPC aceptada; Sam movio un ventilador en Manual y volvio a Automatico
- [x] T2: Arnes de pruebas para Tests/Presets.swift (presets.swift se copia como PresetsUnderTest.swift: con disco sin mayusculas, presets.o y Presets.o chocan)
### Checkpoint 1: helper funciona en el M4 Pro; make test-smc verde con la prueba nueva

### Fase 2: Camino principal
- [x] T3: Modelo de presets y conversion porcentaje->RPM. FanPresets.rpm es la unica formula (la sincronizacion de popup.swift la usa); Automatico se identifica por nombre, va siempre primero y no se borra; JSON ilegible -> presets por defecto
- [x] T4: Elegir preset desde el popup. Probado en el M4 Pro: Medio 5071 RPM, Maximo 7826, Automatico vuelve a auto3. Sync 30/70 y helper ausente cubiertos por codigo (sin syncFansControl; alerta si no esta instalado); se prueban a mano con el editor (T8)
- [x] T5: Temperatura en C con nombre del sensor en la barra. Ya existia el widget Mini y "Sensor to show"; se agrego la unidad C/F y el nombre en el tooltip. Sam usa Hot CPU
### Checkpoint 2: Sam elige Medio desde la barra y los RPM coinciden

### Fase 3: Seguridad
- [x] T6: Salvaguarda termica (sube al maximo y avisa). Probada 2026-11-15 con limite 40: Medio y slider manual subieron a 7826 RPM con notificacion; limite borrado. El limite se lee de Store al abrir la app (cachea): cambiarlo con la app cerrada
- [x] T7: Fail-safe al salir, dormir y perder lectura. Salir probado (auto3, fan_N_mode=0); dormir pendiente de Sam (no se puede despertar el Mac sin sudo)
### Checkpoint 3: todos los Success Criteria de seguridad del spec probados a mano

### Fase 4: Edicion y extras
- [x] T8: Editor de presets en ajustes. Logica con 19 pruebas; la interfaz la revisa Sam (Stats no es alcanzable por control de pantalla)
- [x] T9: Helper vuelve a Automatico si la app se cae (aprobado por Sam 2026-12-22, helper 1.2.2)
- [x] T11: Preset Curva (temperatura -> porcentaje), aprobado por Sam 2026-11-18. Probado en el M4 Pro con carga de CPU 40 s: objetivo 2482 -> 5622 RPM y vuelve a 3198 al parar. Sigue a Hot CPU/GPU de Stats (HID), que marca menos que las claves Tp/Te del SMC
### Checkpoint 4: Success Criteria completos; revision con Sam

### Fase 5: Poda
- [ ] T10: Poda sobre lo tocado

## Risks and Mitigations
| Riesgo | Impacto | Mitigacion |
|---|---|---|
| Helper no registra en macOS 27.2 (Stats#3716) | Alto | T1 primero; si falla, abrir tarea de arreglo antes de seguir |
| Xcode no instalado / sin firma de desarrollo | Alto | Prerrequisito de T1; Sam lo instala |
| wakeListener re-aplica velocidad manual (H2) | Medio | T7 lo cubre con prueba manual dormir/despertar |
| Merges con upstream en popup.swift (1.305 lineas) | Medio | Cambios minimos en popup; logica en presets.swift |
| Arnes de pruebas extrae codigo por texto (fragil) | Bajo | presets.swift autocontenido; se compila entero, sin extraer bloques |
| Crash deja ventiladores en manual (H1) | Medio | Salvaguarda corre en la app; T9 lo cierra en el helper con OK de Sam |

## Open Questions
- Contradiccion de distribucion (solo para Sam o no). No bloquea.
- Limite por defecto 90 C. No bloquea.
- T9 toca el helper con privilegios: requiere OK de Sam.
