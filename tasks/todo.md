# Tareas: fan-presets

Comandos: build = xcodebuild -scheme Stats -destination 'platform=macOS' -configuration Debug -allowProvisioningUpdates CODE_SIGN_IDENTITY="Apple Development" CODE_SIGN_STYLE=Automatic build ; tests = make test-smc ; lint = swiftlint

## Fase 1: Base y riesgo

## Task 1: Spike del helper en macOS 27.2
**Description:** Compilar Stats tal cual con firma de desarrollo, reemplazar el Stats oficial siguiendo el procedimiento de SPEC.md (Boundaries) y comprobar que el helper se instala y mueve un ventilador en el M4 Pro. Sin cambios de codigo; resultado anotado en tasks/plan.md.
**Acceptance criteria:**
- [x] El helper queda registrado (sin EPERM de SMAppService)
- [x] Poner un ventilador en manual cambia los RPM leidos; volver a Automatico los devuelve
**Verification:**
- [x] Build succeeds (Debug, firmado)
- [x] Manual check: RPM antes/despues en el popup de Sensores (Sam)
**Dependencies:** Xcode instalado (Sam)
**Files likely touched:** tasks/plan.md (nota)
**Estimated scope:** XS

## Task 2: Arnes de pruebas para presets
**Description:** Extender Kit/scripts/run-smc-tests.py para compilar y correr Tests/Presets.swift junto con Modules/Sensors/presets.swift (esqueleto vacio).
**Acceptance criteria:**
- [x] make test-smc corre las pruebas de SMC existentes y la nueva
- [x] Una prueba que falla a proposito hace fallar make test-smc
**Verification:**
- [x] Tests pass: make test-smc (76 + 90 SMC, 1 presets)
**Dependencies:** T1
**Files likely touched:** Kit/scripts/run-smc-tests.py, Tests/Presets.swift, Modules/Sensors/presets.swift
**Estimated scope:** S

## Checkpoint 1
- [x] Helper funciona en macOS 27.2
- [x] make test-smc verde
- [x] Revision con Sam

## Fase 2: Camino principal

## Task 3: Modelo de presets y porcentaje->RPM
**Description:** FanPreset (nombre + porcentaje base + ajustes por id de ventilador), JSON, presets por defecto (Automatico, Silencioso 25, Medio 50, Alto 75, Maximo 100), Automatico no borrable. Mover la formula porcentaje->RPM que ya existe en popup.swift a presets.swift y hacer que popup.swift la use (una sola formula). presets.swift no importa AppKit ni Kit.
**Acceptance criteria:**
- [x] rpm(50, min, max) = min + 0.5*(max-min); 120 -> 100 y -5 -> 0; ventilador sin ajuste usa el base
- [x] JSON ida y vuelta devuelve los mismos presets; Automatico siempre presente y no borrable
- [x] La sincronizacion de Stats sigue dando los mismos RPM que antes (misma formula)
**Verification:**
- [x] Tests pass: make test-smc (9 presets)
**Dependencies:** T2
**Files likely touched:** Modules/Sensors/presets.swift, Modules/Sensors/popup.swift, Tests/Presets.swift
**Estimated scope:** S

## Task 4: Elegir preset desde el popup
**Description:** Fila de presets en el popup de Sensores. Elegir uno manual pone cada ventilador en forzado y le envia su RPM; Automatico llama resetFanControl. Si el helper falla, se muestra el error y no se marca activo. Mover un slider a mano deja "Personalizado". Aplicar un preset NO publica syncFansControl (si no, "Synchronize fan's control" pisa los porcentajes por ventilador). Guardar y leer presets en Store.shared (clave fan_presets) desde main.swift.
**Acceptance criteria:**
- [x] Elegir Medio deja cada ventilador en min+0.5*(max-min) (+-1 paso) y Medio marcado
- [x] Con sync activo, un preset 30/70 deja cada ventilador en su porcentaje
- [x] Con el helper no instalado, el preset no queda activo y se ve el error
**Verification:**
- [x] Build succeeds; swiftlint sin errores nuevos (CI)
- [x] Manual check: Medio 5071, Maximo 7826, Automatico auto3 en el M4 Pro (2026-11-15, leido con smc fans)
**Dependencies:** T3
**Files likely touched:** Modules/Sensors/popup.swift, Modules/Sensors/presets.swift, Modules/Sensors/main.swift
**Estimated scope:** M

## Task 5: Temperatura en C con nombre del sensor
**Description:** Que el widget de Sensores en la barra muestre grados C y que el popup diga que sensor es (Stats ya permite elegirlo). Primero verificar cuanto ya existe; cambiar lo minimo.
**Acceptance criteria:**
- [x] La barra muestra la temperatura en C
- [x] El nombre del sensor mostrado es visible para Sam (tooltip)
**Verification:**
- [x] Build succeeds
- [x] Manual check en la barra de menu (Sam, Hot CPU, 2026-11-15)
**Dependencies:** T1
**Files likely touched:** Modules/Sensors/main.swift o popup.swift (por confirmar)
**Estimated scope:** XS-S

## Checkpoint 2
- [ ] Sam elige un preset desde la barra y los RPM coinciden
- [ ] make test-smc y build verdes
- [ ] Revision con Sam

## Fase 3: Seguridad

## Task 6: Salvaguarda termica
**Description:** Funcion pura: con cualquier control manual activo (preset o slider "Personalizado"), si el sensor mas caliente de CPU/GPU >= limite -> maximo; si no hay lectura -> Automatico. Limite leido de Store (fan_guard_limit, por defecto 90), sin interfaz. Engancharla al ciclo de lectura de Sensores y notificar. Se queda en maximo hasta que Sam elija otro preset. No se puede apagar.
**Acceptance criteria:**
- [x] Prueba: 89 C -> nada; 90 C -> maximo; sin lectura -> Automatico; en Automatico no hace nada
- [x] En el Mac, con `defaults write` del limite a 40, tanto un preset como el slider manual suben al maximo en menos de 5 s y llega la notificacion
**Verification:**
- [x] Tests pass: make test-smc (16 presets)
- [x] Manual check con `defaults write <bundle id> fan_guard_limit 40`; al terminar `defaults delete` (sin cambios de codigo)
**Dependencies:** T4
**Files likely touched:** Modules/Sensors/presets.swift, Tests/Presets.swift, Modules/Sensors/main.swift, Modules/Sensors/notifications.swift
**Estimated scope:** M

## Task 7: Fail-safe al salir y dormir
**Description:** En willTerminate y willSleep con preset manual activo -> Automatico. Al despertar NO re-aplicar el preset: ajustar los DOS bloques de wakeListener (el de speedState y el de customSpeed con modo no automatico, que corre aunque "Save the fan speed" este apagado), hallazgo H2.
**Acceptance criteria:**
- [ ] Cerrar la app con Medio activo deja los ventiladores en Automatico
- [ ] Dormir y despertar con Medio activo deja Automatico y el popup lo refleja
**Verification:**
- [ ] Build succeeds
- [ ] Manual check: salir; dormir/despertar
**Dependencies:** T4
**Files likely touched:** Modules/Sensors/main.swift, Modules/Sensors/popup.swift
**Estimated scope:** S

## Checkpoint 3
- [ ] Success Criteria de seguridad del spec probados a mano
- [ ] Revision con Sam

## Fase 4: Edicion y extras

## Task 8: Editor de presets
**Description:** En ajustes de Sensores: crear, renombrar y borrar presets (Automatico protegido), con un slider 0-100 por ventilador.
**Acceptance criteria:**
- [ ] Crear "Render" con 70 aparece en el popup y persiste tras reiniciar
- [ ] Automatico no se puede borrar; valores fuera de 0-100 se recortan
**Verification:**
- [ ] Tests pass: make test-smc
- [ ] Manual check: crear, editar, borrar, reiniciar
**Dependencies:** T3, T4
**Files likely touched:** Modules/Sensors/settings.swift, Modules/Sensors/presets.swift
**Estimated scope:** M

## Task 9: (cuttable, Ask first) Reset del helper si la app se cae
**Description:** Cuando el helper pierde la ultima conexion de la app, vuelve los ventiladores a Automatico antes de apagarse.
**Acceptance criteria:**
- [ ] kill -9 a la app con Medio activo -> ventiladores en Automatico en menos de 5 s
- [ ] Pruebas de ciclo de vida del helper siguen verdes
**Verification:**
- [ ] Tests pass: make test-smc
- [ ] Manual check: kill -9
**Dependencies:** T7 y OK de Sam
**Files likely touched:** SMC/Helper/main.swift, Tests/SMC.swift
**Estimated scope:** S

## Task 11: Preset Curva (temperatura -> porcentaje)
**Description:** Preset con curva lineal de dos puntos (inicio y maximo en C) sobre el sensor mas caliente de CPU/GPU, aplicada en cada lectura con histeresis de 5 puntos. Por defecto Curva 55 -> 85 C. Editor: dos sliders de temperatura para un preset con curva. La salvaguarda (90 C) y el fail-safe no cambian.
**Acceptance criteria:**
- [x] Prueba: bajo inicio -> 0 %, en el medio -> 50 %, desde maximo -> 100 %; inicio >= maximo no rompe
- [x] Prueba: cambios menores a 5 puntos no se aplican; 0 y 100 siempre se aplican
- [x] En el M4 Pro con Curva activa, el objetivo de RPM sigue a la temperatura (leido con smc)
**Verification:**
- [x] Tests pass: make test-smc (25 presets)
- [x] Manual check: Curva activa, leer temperatura y RPM con smc
**Dependencies:** T6, T7, T8; aprobado por Sam 2026-11-18
**Files likely touched:** Modules/Sensors/presets.swift, Tests/Presets.swift, Modules/Sensors/popup.swift, Modules/Sensors/settings.swift
**Estimated scope:** M

## Checkpoint 4
- [ ] Todos los Success Criteria del spec cumplidos
- [ ] CI verde (build, SwiftLint, SMC tests)
- [ ] Revision con Sam

## Fase 5: Poda

## Task 10: Poda
**Description:** Correr la skill poda sobre lo tocado; proponer y esperar OK.
**Dependencies:** Checkpoint 4
**Estimated scope:** XS
