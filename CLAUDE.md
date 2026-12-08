# fan-presets
Fork personal de Stats (github.com/exelban/Stats, app de Mac de monitoreo del sistema); el dueno agrega presets de velocidad de ventiladores en el modulo Sensores.

## Proposito
App de barra de menu para Mac (Apple Silicon) que muestra temperatura en grados C con el nombre del sensor y permite elegir y editar presets de ventiladores.
Los demas modulos de Stats (CPU, red, disco, bateria) se mantienen intactos.
Detalle en SPEC.md; plan y tareas en tasks/.

## Que va aqui / Que NO va aqui
Va aqui:
- Cambios propios: presets, popup y ajustes de Sensores, salvaguarda termica, pruebas de presets.
- Spec, plan y todo del fork (SPEC.md, tasks/).
- Sincronizar con upstream (exelban/Stats) cuando se decida.
No va aqui:
- No abrir PRs al proyecto original. Antes de gh pr create: gh repo set-default spsamuel20/fan-presets; rama base master.
- No editar README.md (es del proyecto original).
- No cambiar otros modulos de Stats sin razon (se quiere el upstream intacto).

## Mapa
```
fan-presets/
  .github/        workflows de CI (build, linter, release, smc-tests) y plantillas de issues
  Kit/            librerias compartidas de Stats (helpers, tipos, scripts, widgets base)
  LaunchAtLogin/  helper de inicio al login (de Stats)
  Modules/        modulos de Stats: Battery Bluetooth CPU Clock Disk GPU Net RAM Remote Sensors
                  (Sensors lleva los cambios propios: presets.swift, popup, settings)
  SMC/            lectura/escritura SMC y Helper privilegiado
  Stats/          app principal (AppDelegate, vistas, Info.plist)
  Stats.xcodeproj proyecto Xcode
  Tests/          pruebas propias (Presets.swift)
  Widgets/        widgets de la app (Supporting Files, Views)
  tasks/          plan.md y todo.md de los presets
  SPEC.md         spec aprobada del fork
  Makefile, exportOptions.plist, .swiftlint.yml, LICENSE   (de Stats)
```

## Reglas de mantenimiento
- Si creas, mueves o borras una carpeta de los primeros niveles, actualiza este Mapa en el mismo commit.
- README.md es del proyecto original: no editarlo.
