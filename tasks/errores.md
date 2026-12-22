# Registro de caidas

Detalle de cada arranque y caida: `~/Library/Logs/Stats-fans.log`. Reportes de macOS: `~/Library/Logs/DiagnosticReports/Stats-*.ips`.
Cada caida nueva se anota aqui con su causa y su arreglo.

| Fecha | Que paso | Causa | Arreglo |
|---|---|---|---|
| 2026-12-16 (3 veces), 2026-12-22 | Stats se cerraba al elegir un preset con la proteccion termica activa | `choosePreset` leia la seleccion despues de que el menu se rehacia: indice fuera de rango | PR #22 |
