# BusBus

App para moverse en calafia y transporte público por Tijuana, hecha en SwiftUI.

- **Inicio** planea el viaje de origen a destino: combina caminatas, esperas y rutas con transbordos, y muestra una alternativa con otras rutas y la opción a pie.
- **Modo viaje** guía cada etapa: avisa al llegar a la parada, al subir y antes de bajar, también con la pantalla bloqueada mediante una actividad en vivo.
- **Rutas** reúne el catálogo de recorridos, con búsqueda, paradas cercanas y avisos del servicio.
- **Favoritos** guarda rutas y listas propias; Casa, Trabajo y los destinos recientes quedan a un toque, también desde Siri y el widget.

El catálogo viene incluido y se guarda en SQLite para usarlo sin conexión desde la primera apertura; la app busca actualizaciones publicadas cada 24 horas. Lo aprendido de tus viajes (esperas, velocidades y ritmo a pie) se queda en el teléfono. La carga y el formato del catálogo están en [Desarrollo](docs/DESARROLLO.md).

## Requisitos

- macOS con Xcode 16.4 o posterior.
- iPhone con iOS 18 o posterior.
- Sin dependencias externas.

## Ejecutar

Para editar en VS Code, abrir `BusBus.code-workspace`. Las tareas y los requisitos del entorno están en [Desarrollo](docs/DESARROLLO.md).

```sh
git clone https://github.com/EstebanColautti/BusBus.git
cd BusBus
open BusBus.xcodeproj
```

La app incluye el catálogo para consultar recorridos sin conexión. Seleccionar el esquema **BusBus**, elegir un simulador de iPhone y ejecutar con `⌘R`. Para un dispositivo físico, configurar el equipo de firma en **Signing & Capabilities**.

## Estructura

```text
BusBus/
  BusBusApp.swift
  TripPlannerView.swift
  CatalogView.swift
  TransitRoute.swift
  LocationService.swift
  Assets.xcassets/
BusBus.xcodeproj/
docs/
  DESARROLLO.md
tests/
  main.swift
```

La compilación para iPhone se verifica en GitHub Actions. Los comandos y el flujo de validación están en [Desarrollo](docs/DESARROLLO.md).

## Administración local

El panel privado administra borradores y publicaciones. El equipo puede editar; el administrador publica, restaura versiones e invita editores. El acceso utiliza doble factor.

Se ejecuta con Node.js 22+, pnpm 11.25 y un entorno de contenedores local. En Windows, las tareas utilizan WSL y Podman. No requiere una cuenta de alojamiento.

```sh
pnpm install --frozen-lockfile
```

En VS Code, ejecutar **Servicios locales** y después **Panel privado**. Abrir `http://127.0.0.1:5173`. El acceso inicial se guarda en `local-data/access.json`; el primer ingreso permite configurar el autenticador. Los archivos de acceso, los respaldos y los datos permanecen fuera de Git.

El procedimiento y la configuración para iPhone están en [Desarrollo](docs/DESARROLLO.md).
