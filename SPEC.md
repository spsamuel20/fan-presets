# Spec: fan-presets (fork de Stats con presets de ventiladores)

Estado: APROBADO por Sam (2026-11-13). Un solo modulo (sin mapa de capacidades).
Base: github.com/exelban/Stats (MIT). Remoto upstream = exelban/Stats. Repo: spsamuel20/fan-presets (privado).

## Objective
App de barra de menu para Mac (Apple Silicon, probada en M4 Pro, macOS 27.2) que:
1. Muestra en la barra la temperatura en grados C y los ventiladores, con el NOMBRE del sensor visible (hoy Sam no sabe cual sensor le muestra Macs Fan Control).
2. Permite elegir desde esa misma barra un PRESET de velocidad de ventiladores (no solo automatico o maximo).
3. Deja a Sam crear y ajustar sus presets a mano.
4. Mantiene intactos los demas modulos de Stats (CPU, red, disco, bateria): Sam los quiere para visibilidad.
Usuario: Sam. Distribucion: ver Open Questions (hay una contradiccion).

## Requirements
- P0: Presets con nombre; cada uno guarda un porcentaje base (0-100) del rango [min,max] que aplica a todos los ventiladores, mas ajustes opcionales por id de ventilador. Un ventilador sin ajuste usa el porcentaje base.
- P0: Preset "Automatico" siempre presente, no se puede borrar (devuelve el control a macOS).
- P0: Elegir preset desde el popup del widget de Sensores (barra de menu).
- P0: Editor de presets (nombre + deslizador por ventilador) en los ajustes del modulo Sensores.
- P0: Salvaguarda termica: si el sensor mas caliente de CPU/GPU se mantiene en o sobre el limite 10 s seguidos (los picos cortos no cuentan), todos los ventiladores suben al maximo y se notifica. Vigila cualquier control manual: un preset o el slider manual de Stats ("Manual"). Siempre activa; no se puede apagar. Al bajar 5 C del limite durante 30 s vuelve sola al preset que habia (o a Automatico si no habia). Elegir un preset mientras esta activa la anula solo hasta que la temperatura baje del limite (decision de Sam D7-D8, 2026-12-09). El limite vive en Store (clave fan_guard_limit, por defecto 100 C, entre 75 y 100) y se mueve en la grafica de curva del popup.
- P0: Fail-safe: al salir la app, al dormir el Mac, o si se pierde la lectura de temperatura con un preset manual activo, volver a Automatico; al abrir, despertar o recuperar la lectura, volver al preset elegido (H22).
- P0: Spike inicial: el helper SMC se registra y mueve un ventilador en macOS 27.2 (issue exelban/Stats#3716).
- P1: Si la app muere (crash), el helper vuelve a Automatico al cerrarse la conexion XPC.
- P1: Presets por defecto: Silencioso 25, Medio 50, Alto 75, Maximo 100.
- P1: Elegir que sensor se muestra en la barra (Stats ya lo permite; solo exponer su nombre).
- P2: Atajo de teclado por preset.
- P1 (aprobado por Sam 2026-11-18, T11): preset "Curva": bajo la temperatura de inicio los ventiladores van al minimo; entre inicio y maximo suben en linea recta; desde la temperatura maxima van al 100 %. Usa el sensor mas caliente de CPU/GPU, con histeresis de 5 puntos para no oscilar. La salvaguarda y el fail-safe siguen mandando.

## Non-Goals
- Modificar la curva automatica de Apple - vive en el firmware del SMC y no es escribible; la curva propia la reemplaza mientras el preset esta activo.
- Editor grafico de curvas con varios puntos - una curva lineal de dos puntos basta.
- Quitar modulos de Stats - encarece cada merge con upstream; se decide despues.
- Mac App Store - los helpers con privilegios no pasan la revision.
- Notarizacion y licencias de pago - dependen de la decision de distribucion.
- Soporte Intel nuevo - se hereda lo que ya hace Stats, sin garantia.
- Tocar el protocolo del helper (SMC/Helper/protocol.swift) - ya trae setFanMode, setFanSpeed, resetFanControl.

## Tech Stack
Swift 5 + AppKit, igual que Stats. Xcode (completo) obligatorio: hoy solo estan las Command Line Tools.
Sin dependencias nuevas. Destino minimo del proyecto: macOS 12 (lo que ya declara Stats).
Persistencia: Store.shared (UserDefaults) con una clave JSON `fan_presets`.

## Commands
Build:  xcodebuild -scheme Stats -destination 'platform=macOS' -configuration Debug -allowProvisioningUpdates CODE_SIGN_IDENTITY="Apple Development" CODE_SIGN_STYLE=Automatic build
Build CI (sin firma, como CI): xcodebuild -scheme Stats -destination 'platform=macOS' -configuration Release archive CODE_SIGNING_ALLOWED=NO
Tests SMC: make test-smc        (corre Kit/scripts/run-smc-tests.py)
Lint:   swiftlint               (config en .swiftlint.yml)
Nota: probar el helper de verdad exige firma de desarrollo con el equipo de Sam (SMAppService); el build sin firma solo compila.

## Project Structure
Modules/Sensors/            -> modulo de ventiladores y temperaturas (3.100 lineas)
Modules/Sensors/presets.swift   -> NUEVO: modelo FanPreset, JSON, porcentaje->RPM, decision de salvaguarda. Logica pura: sin AppKit y sin Kit (ni Store.shared), para que el arnes de pruebas lo compile solo
Modules/Sensors/main.swift      -> guardar/leer presets en Store.shared y enganchar salvaguarda y fail-safe (cambio pequeno)
Modules/Sensors/popup.swift     -> fila de presets en el popup (cambio pequeno)
Modules/Sensors/settings.swift  -> editor de presets (cambio pequeno)
SMC/Helper/                 -> helper con privilegios (NO se cambia en v1)
Tests/Presets.swift         -> NUEVO: pruebas de la logica pura
SPEC.md, tasks/plan.md, tasks/todo.md -> spec y plan

## Code Style
Imitar Stats: Swift plano, sin capas nuevas, Store.shared para ajustes, NotificationCenter para eventos.
```swift
public struct FanPreset: Codable, Equatable {
    public let name: String
    public var percent: Int              // base 0...100 para todos los ventiladores
    public var overrides: [Int: Int]     // id de ventilador -> 0...100 (opcional)

    public func percent(for fanId: Int) -> Int {
        Swift.max(0, Swift.min(100, self.overrides[fanId] ?? self.percent))
    }
}
```
La conversion porcentaje->RPM ya existe en popup.swift (sincronizacion de ventiladores, setSpeed). Se mueve a presets.swift como una sola funcion y popup.swift la usa; no se escribe una segunda formula.
Commits pequenos, mensajes en espanol ASCII. Cambios quirurgicos: solo lo que pide cada tarea.

## Testing Strategy
- Logica pura (porcentaje->RPM, limites, decision de salvaguarda, JSON de presets): pruebas automaticas en Tests/Presets.swift, corridas por el mismo arnes que make test-smc (verificar en la tarea 1 que el arnes compila archivos nuevos).
- Hardware (mover ventiladores, helper, dormir, salir): prueba manual en el M4 Pro con checklist en tasks/plan.md.
- CI existente (build, SwiftLint, SMC tests) debe seguir verde en cada PR.

## Boundaries
- Always: aplicar valores solo via el helper; recortar porcentajes a 0-100 antes de enviar; volver a Automatico al salir/dormir/perder lectura; correr swiftlint y make test-smc antes de commitear; conservar LICENSE y avisos de copyright de Stats.
- Ask first: agregar dependencias; cambiar el protocolo del helper; cambiar bundle id o equipo de firma; quitar modulos de Stats; cualquier paso de distribucion (notarizar, publicar, cobrar); limpiar el historial del .dmg de 55 MB.
- Never: desactivar la salvaguarda termica; escribir al SMC sin pasar por el helper; empujar a upstream (exelban/Stats); force push; commitear certificados, claves o perfiles de firma; borrar para siempre el Stats instalado de Sam.
- Reemplazo del Stats oficial (aprobado por Sam 2026-11-13, se hace en T1 cuando el fork compile): cerrar Macs Fan Control durante las pruebas; desinstalar el helper del Stats oficial desde sus ajustes; cerrar Stats y mover /Applications/Stats.app a la Papelera; conservar ~/Library/Preferences/eu.exelban.Stats.plist; instalar el build del fork en /Applications. Queda una sola version (mismo bundle id eu.exelban.Stats).

## Success Criteria
- Given el helper aprobado y un preset Medio (50), when Sam lo elige, then cada ventilador va a min + 0.5*(max-min) RPM (+-1 paso) y el popup marca Medio como activo.
- Given un preset manual o el slider manual activo, when el sensor mas caliente de CPU/GPU se mantiene en o sobre el limite (por defecto 100 C) 10 s seguidos, then todos los ventiladores suben al maximo en menos de 5 s y sale una notificacion; se queda en maximo hasta que Sam elija otro preset. Un pico mas corto no la activa.
- Given un preset con ventilador 0 al 30 y ventilador 1 al 70 y "Synchronize fan's control" activo, when Sam lo elige, then cada ventilador queda en su propio porcentaje (aplicar un preset no dispara la sincronizacion).
- Given un preset sin ajuste para un ventilador, when se aplica, then ese ventilador usa el porcentaje base.
- Given un preset manual activo, when Sam cierra la app o el Mac duerme, then los ventiladores quedan en Automatico.
- Given un preset manual activo, when falla la lectura de temperatura, then se vuelve a Automatico (fail-safe).
- Given la barra de menu, when el sensor tiene lectura, then se ve la temperatura en C junto al nombre del sensor.
- Given presets guardados, when se reinicia la app, then los presets siguen y "Automatico" sigue presente.
- Negative: given un porcentaje de 120 o -5, when se guarda, then se recorta a 100 o 0 y nunca se envia fuera de [min,max].
- Negative: given el helper no instalado o rechazado, when Sam elige un preset, then se muestra el error y el preset NO aparece como activo.
- Negative: given el preset "Automatico", when Sam intenta borrarlo, then no se puede.
- Given el preset Curva (inicio I, maximo M) activo, when el sensor mas caliente esta bajo I, then los ventiladores van al minimo; en (I+M)/2 van al 50 % (+-5); desde M van al 100 %.
- Given el preset Curva activo, when la temperatura cambia menos de lo que mueve 5 puntos de porcentaje, then no se envia una velocidad nueva.

## Open Questions
- CONTRADICCION de distribucion: Sam dijo "No es solo para mi" y despues eligio "Es solo para mi". La v1 se construye local y sirve en ambos casos. Responde: Sam. Bloquea: no (bloquea notarizar/publicar).
- Limite de temperatura por defecto: resuelto, 100 C con 10 s sostenidos (Sam, 2026-12-09: prefiere silencio a rendimiento; el M4 Pro pasa de 90 C en carga y se protege solo cerca de 105 C).
- Salvaguarda "subir al maximo" elegida por Sam; no vuelve sola al preset (propuesta, evita oscilar). Responde: Sam. Bloquea: no.
- RESUELTO 2026-11-13: Xcode 27.2 instalado; firma con el Personal Team de Sam (T2UYT4U698), certificado Apple Development.
- Nombre definitivo de la app (provisional: fan-presets). Responde: Sam. Bloquea: no.
- RESUELTO 2026-11-13 (T1): el helper registra y mueve ventiladores en macOS 27.2 con firma de desarrollo.
