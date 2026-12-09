# Guía para usar el programa de compilación automática en Windows

En una máquina Windows normal, el destinatario **no** necesita Linux, VirtualBox, SSH ni el
clon de la VM. El kit `m2tw-build-tool-windows-…` contiene el gestor gráfico y el motor de
compilación que instala las herramientas, prepara el código fuente, compila **REX** (Rome:
Total War) y/o **M2EX** (Medieval II: Total War) y empaqueta los resultados.

Hay dos formas de usarlo: el **gestor gráfico** (recomendado) o el **aprovisionador por línea
de comandos** (alternativa manual).

---

## 1. Gestor gráfico (recomendado)

1. Descomprime el kit en el PC Windows, por ejemplo `C:\m2tw-build-tool\` (mantén la carpeta
   `windows\` junto a `pipeline\`; el gestor encuentra el motor de compilación ahí).
2. Haz doble clic en `windows\M2TW-Build-Manager.cmd` y acepta el aviso de UAC (el gestor se
   eleva solo porque instala herramientas y compila).
3. Pestaña **Dependencies** (dependencias):
   - Revisa qué falta y el tamaño aproximado de descarga e instalación.
   - Antes de instalar Visual Studio por primera vez, el programa pregunta qué **perfil de
     Visual Studio 2026** usar:
     - **Minimal build-only** (recomendado): solo lo necesario para compilar; es la
       configuración con la que se han hecho las comprobaciones hasta ahora.
     - **Repository README parity**: canal *Insiders* y toda la lista de cargas de trabajo y
       componentes que pide el README del repositorio m2tw (incluye los componentes *Preview*
       de MSVC/ATL/MFC, .NET desktop, Game development with C++, CMake, Boost.Test, ASAN,
       Build Insights, perfilado, IntelliCode, JIT, Roslyn, Git, vcpkg…). Es un **intento de
       reproducir** lo que pide ese README; el README puede cambiar en el futuro.
   - Pulsa **Install missing**. La instalación de Visual Studio puede tardar 30–90 minutos y
     puede pedir un reinicio.
   - **GitHub Desktop** aparece como herramienta **opcional**: se puede instalar desde aquí,
     pero no es necesaria para compilar.
4. Pestaña **Build** (compilar):
   - La fuente por defecto es la **rama git `2022`**: cada vez que pulsas **Build**, el gestor
     descarga primero el commit más reciente de esa rama (clon gestionado por la herramienta) y
     compila ese commit. Muestra el commit anterior y el nuevo en el registro.
   - También puedes elegir un **archivo zip**, una **carpeta ya extraída**, o **tu propio clon
     local**. Un clon local nunca se actualiza ni se modifica automáticamente: el git lo
     gestionas tú.
   - Elige configuración (`Fast`, `Debug`, `Release`, `Bench`, `Retail`) y objetivo (REX, M2EX o
     ambos) y pulsa **Build**. El registro se muestra en vivo; **Dry run** solo comprueba la
     preparación (no descarga ni compila nada). `Retail` es la configuración de distribución;
     `Fast` y `Bench` son configuraciones de desarrollo que el programa empaqueta en **zip**
     con su empaquetador nativo, mientras que `Debug`, `Release` y `Retail` usan el
     empaquetador `build.py` del repositorio (`.7z`). Los paquetes se llaman
     `REX-<Config>` / `M2EX-<Config>` (`.7z` o `.zip` según la configuración).
5. Pestaña **Storage**: cuántas compilaciones terminadas se conservan (las antiguas se pueden
   borrar). Pestaña **Games** (opcional): detecta instalaciones del juego y copia la
   compilación en una copia gestionada o en una carpeta que elijas (las bibliotecas de Steam
   son de solo lectura).

Si ya tienes Visual Studio instalado, el gestor **pregunta antes de modificarlo** (cambiar a
Insiders y añadir componentes) y tiene una casilla para dejar de preguntar; también hay una
acción explícita **Apply profile to existing Visual Studio…** en la pestaña **Settings**.

---

## 2. Aprovisionador por línea de comandos (alternativa)

El gestor gráfico llama internamente a `pipeline\guest\provision-and-build.ps1`; también se
puede usar directamente, por ejemplo en una máquina sin interfaz o para automatizar.

Copia a una sola carpeta del PC Windows (p. ej. `C:\m2tw-build\`):

```text
provision-and-build.ps1
build.ps1
INSTALL-AND-BUILD.cmd     (lanzador opcional)
```

Los tres están dentro del kit compartido, en `pipeline/guest/`.

### Con PowerShell elevado (recomendado)

1. Abre **PowerShell**.
2. Clic derecho → **Ejecutar como administrador**.
3. Cámbiate a la carpeta y ejecuta:

```powershell
cd C:\m2tw-build

powershell -ExecutionPolicy Bypass -File .\provision-and-build.ps1 `
  -SourceZip "D:\m2tw-2022.zip" `
  -Config Release -Target all
```

O bien, para una carpeta ya extraída:

```powershell
powershell -ExecutionPolicy Bypass -File .\provision-and-build.ps1 `
  -SourceDir "D:\m2tw-2022" `
  -Config Release -Target all
```

Si ya tienes un clon del repositorio, el aprovisionador puede usarlo tal cual (no hace `git
fetch` por ti):

```powershell
powershell -ExecutionPolicy Bypass -File .\provision-and-build.ps1 `
  -ReuseExistingRepo -RepoPath "C:\dev\m2tw" `
  -Config Release -Target all
```

Opciones útiles: `-VsProfile minimal|readme` (perfil de Visual Studio),
`-VsChannel Stable|Insiders` (solo con el perfil minimal), `-SkipVcpkg`, `-SkipBuild`,
`-CheckOnly`, `-PreflightOnly`. La referencia completa está en
[PROVISION-BUILD.md](../pipeline/PROVISION-BUILD.md).

### Con el lanzador

Desde un Símbolo del sistema con permisos elevados:

```bat
cd /d C:\m2tw-build
INSTALL-AND-BUILD.cmd -SourceZip "D:\m2tw-2022.zip" -Config Release -Target all
```

O haz doble clic en `INSTALL-AND-BUILD.cmd`: solicitará la elevación por UAC, pero aun así
tendrás que pasar los argumentos de origen, por lo que la vía de PowerShell/Símbolo del
sistema es más sencilla.

---

## Si la máquina no tiene unidad `F:`

Las rutas predeterminadas son `F:\m2tw`, `F:\m2tw-ci` y `F:\tools`. En una máquina que solo
tiene `C:`:

```powershell
.\provision-and-build.ps1 `
  -SourceZip "D:\m2tw-2022.zip" `
  -RepoPath "C:\m2tw" `
  -PipelineRoot "C:\m2tw-ci" `
  -ToolsDir "C:\tools" `
  -Config Release -Target all
```

---

## Qué ocurre

- Instala Git, Python 3, 7-Zip, NuGet y Visual Studio 2026 con la carga de trabajo/SDK de
  escritorio C++ (o el conjunto completo del perfil *Repository README parity*, si se elige).
- Inicializa vcpkg (reintenta hasta 3 veces, con 30 s de espera entre intentos) y restaura los
  paquetes NuGet (`nuget restore` o, si no hay `nuget.exe`,
  `msbuild <sln> /t:Restore /p:RestorePackagesConfig=true`).
- Prepara el código fuente, lo valida y crea un commit sintético de git si es necesario.
- Ejecuta `build.ps1` y empaqueta REX y/o M2EX: `Debug`, `Release` y `Retail` con el
  empaquetador `build.py` del repositorio (`.7z`); `Fast` y `Bench` con el empaquetador nativo
  de la herramienta (`.zip`).
- Si el primer build tras una actualización del repositorio falla con
  `error C1083 ... unity_*.cpp` (archivos unity generados obsoletos), la herramienta lo
  detecta, borra las carpetas `obj` afectadas y reintenta automáticamente (hasta 2 intentos
  por solución). No hace falta tocar nada a mano.
- Escribe los resultados en:

```text
F:\m2tw-ci\outbox\<run-id>\
F:\m2tw-ci\logs\provision-<run>.log
F:\m2tw-ci\state\provision-<run>.json
```

(o en las rutas correspondientes `C:\m2tw-ci\...` si se sobrescriben).

---

## Notas para el destinatario

- Necesita **Administrador**, **internet** y aproximadamente **45–60 GiB libres** para el
  perfil mínimo (el perfil *Repository README parity* ocupa bastante más, sobre todo en
  Visual Studio), además de espacio en `C:` para Visual Studio.
- La instalación de Visual Studio puede tardar **30–90 minutos** y puede solicitar un
  reinicio; reinicia y vuelve a ejecutar si Windows lo pide.
- La compilación por rama (la opción por defecto del gestor) necesita **Git + acceso al
  repositorio privado** `<owner>/<game-repo>`; si no lo tienes, usa un zip/carpeta o un clon local.
  El inicio de sesión de GitHub Desktop no da credenciales a `git.exe`: para la descarga
  automática usa Git Credential Manager o `gh auth login` una vez.
- Con el perfil *Repository README parity* se instala el toolset **Preview** de MSVC y las
  compilaciones lo usan automáticamente. Las compilaciones verificadas hasta ahora se hicieron
  con el toolset estable v145, así que conviene probar una compilación real antes de confiar
  en el perfil completo.
- `-Config` acepta `Fast`, `Debug`, `Release`, `Bench` o `Retail` (por defecto `Release`);
  `Retail` es la configuración de distribución y `Fast`/`Bench` son configuraciones de
  desarrollo que se empaquetan en `.zip`. `-Target` acepta `all`, `rex` o `m2ex`.
- El destinatario debe aportar su propio `m2tw-2022.zip` o carpeta de código fuente con
  licencia (o su propio clon); el kit de herramientas no incluye el código fuente del juego ni
  las compilaciones.
- Todavía no se ha probado una instalación completa en un Windows limpio de principio a fin,
  así que la primera ejecución es la ejecución de validación. El programa registra cada etapa
  y termina con un código distinto de cero si hay un fallo.

## Más información

- [PROVISION-BUILD.md](../pipeline/PROVISION-BUILD.md): referencia completa de las opciones
  del aprovisionador y del motor de compilación.
- `build-guide/BUILD-GUIDE.md` (incluida en el repositorio): referencia manual de
  compilación en una VM de Windows (matriz completa de configuraciones, tiempos de compilación,
  solución de problemas).
- [`docs/HOW_COMPILE.md`](https://github.com/<owner>/<game-repo>/blob/2022/docs/HOW_COMPILE.md) en
  la rama `2022` del repositorio m2tw (privado): guía upstream de compilación (requisitos,
  configuraciones, tiempos y organización del build).
