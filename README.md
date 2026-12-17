<p align="center">
  <img src="Support/icon-preview.png" width="128" alt="Icono de MiNotch">
</p>

<h1 align="center">MiNotch</h1>

<p align="center">
  Lo que suena, el volumen y un Pomodoro, dentro del notch del MacBook.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/versi%C3%B3n-0.3.0-1d1d1f" alt="Versión 0.3.0">
  <img src="https://img.shields.io/badge/macOS-14%2B-1d1d1f" alt="macOS 14 o posterior">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-1d1d1f" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-5.9-f05138" alt="Swift 5.9">
  <img src="https://img.shields.io/badge/dependencias-ninguna-2ea44f" alt="Sin dependencias">
  <img src="https://img.shields.io/badge/licencia-MIT-2ea44f" alt="Licencia MIT">
</p>

<p align="center">
  <img src="docs/captura.png" width="648" alt="MiNotch desplegado: canción, volumen, sonido ambiental y Pomodoro">
</p>

Utilidad nativa para el notch de los MacBook. En reposo no se ve: el notch sigue siendo el notch. Cuando algo suena o corre un Pomodoro, le salen dos alas pequeñas, como la Dynamic Island del iPhone. Al pasar el ratón por encima se hace un poco más grande, con un contorno y una barra de agarre, para avisar de que reacciona; con un clic (o ⌥Espacio) se despliega con los controles de reproducción, el volumen del Mac, dos sonidos ambientales sintetizados en tiempo real y un temporizador Pomodoro.

## Índice

- [Qué hace](#qué-hace)
- [Requisitos](#requisitos)
- [Instalación](#instalación)
- [Uso](#uso)
- [Cómo funciona](#cómo-funciona)
- [Estructura del proyecto](#estructura-del-proyecto)
- [Problemas frecuentes](#problemas-frecuentes)
- [Desarrollo](#desarrollo)
- [Versiones](#versiones)
- [Licencia](#licencia)

## Qué hace

- **Reposo.** Sin nada sonando ni Pomodoro en marcha, no dibuja nada. Si hay algo, el notch se alarga por los lados, siempre a la altura de la barra de menús: nunca cuelga sobre las ventanas.
  - Música o vídeo: mini carátula a la izquierda y, a la derecha, unas barras que se mueven mientras suena, del color de la carátula. Al pausar se quedan como puntos y, si no se reanuda, a los 8 segundos se recoge.
  - Pomodoro: anillo de progreso a la izquierda, que avanza de forma continua, y minutos que quedan a la derecha («24m»; el último minuto, en segundos). Naranja para concentrarse, verde para el descanso.
  - Las dos cosas: carátula a la izquierda y anillo con los minutos dentro a la derecha (el último minuto se lee «1»).
  - Cuando algo empieza o termina no aparece ni desaparece de golpe: las alas salen del notch o se recogen dentro, y el contenido se encoge y se desenfoca al irse. Con «Reducir movimiento» activado, las barras se quedan quietas y el contenido solo se funde.
- **Gesto lateral.** Pulsar el notch y arrastrar hacia un lado (o deslizar dos dedos en el trackpad) cambia lo que enseña en reposo: todo, solo la música, solo el Pomodoro o nada. Un clic rápido, en cambio, lo abre. Vuelve a lo automático cuando algo empieza o termina.
- **Pantalla completa.** En una app o un vídeo a pantalla completa de macOS (el botón verde, o la pantalla completa de YouTube en Safari o Chrome) el notch cerrado no enseña nada; se puede desactivar. Un clic en el notch o ⌥Espacio lo siguen abriendo. Las apps que llenan la pantalla sin usar ese modo, como algunos juegos, no se detectan.
- **Desplegado** (clic en el notch, o ⌥Espacio):
  - Carátula, título y artista de lo que suena, con anterior, reproducir/pausa y siguiente.
  - Volumen del Mac, sincronizado en los dos sentidos: si se cambia con el teclado, la barra se mueve.
  - Lluvia y ruido marrón, sintetizados al vuelo (0 KB de audio), con su propio volumen.
  - Pomodoro de 25 o 50 minutos y descanso de 5, con iniciar/pausar y reiniciar.
- **Música, YouTube y el resto.** Apple Music por su canal nativo; cualquier otra app que macOS muestre en «Ahora suena» (YouTube en el navegador, Spotify, pódcast) por un canal universal.
- **Silencio por defecto.** El Pomodoro termina con un pulso visual, sin sonido. «Auto-ambiente» viene apagado y, aunque se active, lo que pone nunca suena por los altavoces internos del Mac: ni al empezar ni si después se desconectan los auriculares.
- **Sin estorbar.** Cerrado, todos los clics atraviesan la ventana: la barra de menús funciona igual que sin la app. Si el Mac no tiene una pantalla con notch (tapa cerrada con un monitor externo), se oculta.
- **Consumo mínimo en reposo.** Con el notch cerrado no hay temporizadores por segundo (salvo en el último minuto de un Pomodoro). Las barras de la música y el anillo del Pomodoro los anima Core Animation: la app describe la animación una vez y la dibuja el servidor de ventanas, sin trabajo de MiNotch en cada fotograma (0,00 s de CPU en 20 s con las barras en marcha). Para no forzar la pantalla a 120 Hz, las barras piden 30 fotogramas por segundo y el anillo, que avanza una fracción de píxel por segundo, solo unos pocos. De fondo solo quedan un proceso auxiliar que espera los avisos del sistema sobre lo que suena (no pregunta nada; 0,01 s de CPU en 20 s) y el aviso del ratón, que solo despierta la app cuando el ratón se mueve.
- Sin icono en el Dock, solo uno en la barra de menús.

<p align="center">
  <img src="docs/cerrado.png" width="320" alt="MiNotch en reposo: con música, con un Pomodoro y con las dos cosas">
</p>

## Requisitos

| | |
|---|---|
| Equipo | MacBook con notch (MacBook Pro de 14 y 16 pulgadas desde 2021, MacBook Air desde M2) |
| Sistema | macOS 14 Sonoma o posterior |
| Procesador | Apple Silicon (todos los MacBook con notch lo son) |
| Para compilar | Command Line Tools de Xcode (`xcode-select --install`); no hacen falta si se instala desde el `.dmg` |

No hace falta Xcode completo ni cuenta de desarrollador.

## Instalación

### Arrastrando la app (lo más sencillo)

1. Descarga `MiNotch-x.y.z.dmg` desde la sección [Releases](https://github.com/pttb6dhg24-tech/MiNotch/releases).
2. Ábrelo con doble clic.
3. Arrastra **MiNotch** sobre la carpeta **Aplicaciones**.
4. Ábrelo desde Launchpad o Spotlight.

La app no está notarizada por Apple, así que la primera vez macOS la bloqueará. Para autorizarla: intenta abrirla, ve a **Ajustes del Sistema → Privacidad y seguridad**, baja hasta el aviso sobre MiNotch y pulsa **Abrir igualmente**. Solo hace falta una vez.

### Desde el código

Hacen falta las Command Line Tools (`xcode-select --install`). Al compilarlo en tu propio Mac no aparece ningún aviso de seguridad.

```bash
git clone https://github.com/pttb6dhg24-tech/MiNotch.git
cd MiNotch
./build.sh install
```

`install` compila en modo release, copia `MiNotch.app` a `/Applications` y la abre.

Si solo quieres generar la app sin instalarla:

```bash
./build.sh
open build/MiNotch.app
```

### Primer arranque

La primera vez que MiNotch hable con Música, macOS preguntará si permites que «MiNotch» controle «Música». Hay que aceptar para ver la carátula y usar los botones con Música. Lo que suena en otras apps no necesita ningún permiso.

Si se rechazó por error, se puede cambiar en **Ajustes del Sistema → Privacidad y seguridad → Automatización**.

### Abrir al iniciar sesión

Icono de la barra de menús → **Abrir al iniciar sesión**. La app tiene que estar en la carpeta Aplicaciones.

Se puede desactivar desde el mismo menú o en **Ajustes del Sistema → General → Ítems de inicio**.

### Desinstalar

Salir desde el icono de la barra de menús y borrar `/Applications/MiNotch.app`. Para borrar también las preferencias (duración elegida, volumen ambiental, auto-ambiente):

```bash
defaults delete local.minotch
```

## Uso

| Acción | Cómo |
|---|---|
| Desplegar | Clic en el notch, o ⌥Espacio. Para que se abra solo con dejar el ratón encima 0,15 s: icono de la barra de menús → **Abrir al pasar el ratón** |
| Recoger | Sacar el ratón, hacer clic fuera, o ⌥Espacio otra vez |
| Cambiar lo que se ve en reposo | Pulsar el notch y arrastrar hacia un lado, o dos dedos hacia un lado sobre él (trackpad o Magic Mouse) |
| Pantalla completa | Icono de la barra de menús → **Ocultar en pantalla completa** (activado de serie) |
| Silenciar el Mac | Clic en el icono del altavoz, a la izquierda de la barra de volumen; otro clic lo devuelve |
| Sonido ambiental | **Lluvia** y **Ruido marrón** se encienden y apagan por separado; se pueden mezclar |
| Duración del Pomodoro | **25m**, **50m** o **5m** (descanso); no se cambia con el temporizador en marcha, y cambiarla en pausa empieza el bloque de cero |
| Auto-ambiente | Al empezar un enfoque pone el último sonido ambiental usado, solo con auriculares o altavoces externos |
| Arrancar con el Mac | Icono de la barra de menús → **Abrir al iniciar sesión** |
| Cerrar | Icono de la barra de menús → **Salir de MiNotch** (⌘Q) |

Abierto con ⌥Espacio, el panel se queda abierto aunque el ratón no esté encima, hasta que el ratón entra y vuelve a salir, se hace clic fuera o se repite el atajo.

## Cómo funciona

### La ventana

Es un `NSPanel` sin bordes y no activable (`[.borderless, .nonactivatingPanel]`) en el nivel `statusBar + 1`, justo por encima de la barra de menús. Con `[.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]` aparece en todos los espacios, también sobre apps a pantalla completa, y queda fuera de ⌘\` y de Mission Control. Nunca se queda con el teclado: pulsar sus botones no le quita el foco a la app en la que estás.

La posición sale de `auxiliaryTopLeftArea` y `auxiliaryTopRightArea` de la pantalla: el hueco entre ambas es el notch. Al conectar o desconectar monitores (`didChangeScreenParametersNotification`) se recalcula; si ninguna pantalla tiene notch, el panel se oculta.

La ventana mide siempre lo mismo que el estado desplegado y la animación ocurre entera en SwiftUI, sin redimensionar la ventana. Lo único que cambia en cada fotograma es la silueta y la máscara que recorta el contenido; los textos y botones no se vuelven a maquetar. Al recogerse, la vista interior se destruye (`if isExpanded`) y deja de ocupar memoria gráfica.

### El ratón

Cerrado, la ventana tiene `ignoresMouseEvents = true`: cualquier clic pasa a lo que haya debajo. Para saber si el cursor llega al notch se usa un monitor global de movimiento del ratón, que solo despierta a la app cuando el ratón se mueve y hace una comprobación de rectángulo. Con el cursor sobre el notch, este crece (12 puntos por lado y 6 hacia abajo, con un contorno fino y una pequeña barra de agarre, para que se note que se puede pulsar incluso sobre una barra de menús oscura) y la ventana empieza a recibir el ratón, solo en esa zona: un clic rápido lo despliega, pulsar y arrastrar hacia un lado cambia lo que enseña, y el gesto con dos dedos llega a MiNotch en lugar de a la app de debajo. Clic y arrastre se distinguen al soltar: si el ratón se movió menos de 6 puntos es un clic; si se arrastró 30 puntos en horizontal, el contenido sigue al ratón con resistencia elástica, cambia una vez con un toque háptico y al soltar no se abre. Al salir, vuelve a dejarlo pasar todo.

Abrir con un clic, y no al pasar el ratón, es lo que deja sitio al gesto: si el panel se abriera solo, el gesto casi nunca llegaría a tiempo. Quien prefiera abrir al pasar el ratón puede activarlo en el menú; entonces se despliega tras 0,15 s con el cursor encima.

El gesto lateral se escucha solo mientras el cursor está sobre el notch: el resto del tiempo, desplazarse en otras apps no despierta a MiNotch. Solo cuentan los gestos con fases (trackpad o Magic Mouse), no la rueda de un ratón, y cada gesto hace un único cambio, con un toque háptico en el trackpad.

### Pantalla completa

macOS no ofrece una API pública para saber si otra app está a pantalla completa. MiNotch pregunta al servidor de ventanas el tipo del espacio actual de la pantalla con notch (`CGSCopyManagedDisplaySpaces`, el mismo dato que usan gestores de ventanas como yabai), solo cuando cambia el espacio activo. No pide permisos ni consulta nada periódicamente. Es una vía no oficial: si desapareciera, el notch simplemente se vería también en pantalla completa.

El atajo ⌥Espacio se registra con `RegisterEventHotKey` de Carbon, que no pide el permiso de Accesibilidad y no ve ninguna otra pulsación del teclado.

### Lo que suena

Hay dos canales:

1. **Música.** Música publica la notificación distribuida `com.apple.Music.playerInfo` con título, artista y estado cada vez que algo cambia. MiNotch la escucha y no pregunta nada mientras no llega. Música emite cada cambio dos veces y el primer aviso aún lleva el estado anterior: se espera 0,15 s y se aplica el último. Al pausar, el segundo puede tardar hasta unos 230 ms, así que lo pedido desde el notch se mantiene hasta que Música lo confirma y ningún aviso viejo lo deshace. AppleScript solo se usa para la carátula, el estado al arrancar y los botones, y nunca con Música cerrada, para no abrirla sin querer.

   Algunas canciones, sobre todo de emisoras, no llevan carátula dentro, o la reciben más tarde. Entonces ni AppleScript ni el sistema la dan como imagen: Música solo anuncia su dirección en los servidores de imágenes de Apple (`mzstatic.com`), de donde la descarga ella misma. MiNotch la descarga de ahí, a 160 px, solo si esa dirección es de ese dominio y la canción coincide con la que suena. Si otra app ocupa «Ahora suena» en el Centro de control (un vídeo en pausa), esa dirección no se puede leer y la carátula aparece cuando la app lo deja. Es la única conexión a la red que hace MiNotch.
2. **Cualquier otra app.** macOS sabe qué suena (lo que muestra el Centro de control), pero no ofrece una API pública y el framework privado MediaRemote solo responde a procesos firmados por Apple. `NowPlayingAdapter` es una biblioteca mínima que se carga dentro de `/usr/bin/perl`, que sí lo está. Como proceso auxiliar, se suscribe a los avisos de MediaRemote y escribe una línea solo cuando cambia algo: al pausar en el navegador, el notch se entera en unas décimas de segundo (medido: 0,28 s desde la orden, frente a 2-3 s cuando preguntaba cada 3 s). Mientras suena sin cambios, MediaRemote no avisa y el proceso no trabaja. Termina solo cuando se cierra MiNotch, aunque sea de golpe. Por si acaso, se vuelve a leer al abrir el notch y al despertar el Mac. La miniatura llega por la misma biblioteca: pide la imagen, la escribe y termina.

   Si esa vía no está disponible (falta la biblioteca o la función de avisos de MediaRemote, por ejemplo en una versión futura de macOS) o el proceso se cae dos veces seguidas, MiNotch vuelve solo a la de antes: un proceso de `/usr/bin/osascript` que pregunta cada 3 segundos con el notch cerrado y cada segundo con el notch abierto.

Se muestra la otra app cuando el sistema la da como «lo que suena», salvo que esté en pausa y Música esté sonando.

Limitaciones de la vía universal:

- La miniatura es la que publique la app, a veces pequeña (YouTube entrega 150 px).
- Anterior y siguiente dependen de que la app los atienda; en una web con un solo vídeo no hacen nada.
- Es una vía no oficial. Si una versión futura de macOS la cierra, Música seguirá funcionando.

### El sonido ambiental

Un único `AVAudioSourceNode` conectado a un `AVAudioEngine` genera las dos capas muestra a muestra:

- **Ruido marrón:** ruido blanco integrado con fuga, que deja sobre todo los graves.
- **Lluvia:** ruido rosa filtrado en banda (aprox. 380 Hz a 3,2 kHz), con un vaivén lento de intensidad y gotas sueltas de unos 12 ms.

Cada capa tiene su ganancia, que se acerca a su objetivo muestra a muestra: así el fundido de entrada de 1,5 s, el de salida y los cambios de volumen nunca chasquean. El canal izquierdo y el derecho usan ruido distinto, lo que da amplitud estéreo. El hilo de audio no reserva memoria ni toma cerrojos.

El motor solo corre mientras suena algo: `engine.start()` al encender un sonido y `engine.stop()` cuando se apaga el último, tras el fundido.

### El Pomodoro y la regla anti-biblioteca

El final de cada bloque se programa con su fecha exacta. Aparte, un temporizador refresca la cuenta atrás cada segundo con el notch abierto o en el último minuto; cerrado, el notch enseña minutos y basta con despertar una vez por minuto, justo cuando cambia la cifra.

«Auto-ambiente» viene desactivado. Si se activa, al empezar un bloque de enfoque se consulta en CoreAudio la salida predeterminada: si pueden ser los altavoces internos del Mac no suena nada, para que un descuido no se oiga en una biblioteca o una oficina. Cuentan como altavoces internos también una «Salida múltiple» o un dispositivo agregado que los incluya, y los enrutadores de audio virtuales (en la duda, se calla). Con auriculares (Bluetooth, USB o de cable) o altavoces externos, pone el último sonido usado (la primera vez, ruido marrón) y lo apaga al terminar el bloque. Si con el bloque en marcha la salida cambia a los altavoces del Mac (por ejemplo, porque se desconectan los auriculares), lo que puso el auto-ambiente se apaga en ese momento. Un sonido encendido a mano sigue a la salida nueva, como cualquier otro audio.

El final del Pomodoro es siempre silencioso: con el notch cerrado, el anillo se completa y parpadea junto a una marca de verificación; con el notch abierto, parpadea el reloj. Se ve aunque el Pomodoro estuviera oculto con el gesto o se esté a pantalla completa.

### El volumen del sistema

Se lee y se escribe el volumen y el silencio del dispositivo de salida predeterminado con CoreAudio. MiNotch se suscribe a sus cambios y a los cambios de salida, así que la barra se mueve en cuanto el volumen cambia por cualquier vía, sin consultar nada periódicamente. Si la salida no permite cambiar el volumen (algunas pantallas HDMI), la barra se desactiva.

## Estructura del proyecto

```
MiNotch/
├── Package.swift                Paquete de Swift Package Manager
├── build.sh                     Compila, empaqueta la .app, la instala o crea el .dmg
├── Support/
│   ├── Info.plist               Identidad de la app, LSUIElement, permiso de Automatización
│   ├── AppIcon.icns             Icono de la aplicación
│   ├── make-icon.swift          Dibujo vectorial del icono
│   └── make-icon.sh             Genera AppIcon.icns a partir del dibujo
├── Sources/NowPlayingAdapter/
│   └── Adapter.swift            Biblioteca que obtiene la miniatura de otras apps
└── Sources/MiNotch/
    ├── main.swift               Punto de entrada
    ├── AppDelegate.swift        Arranque, barra de menús, inicio de sesión
    ├── NotchWindow.swift        Panel, posición, multi-monitor, ratón, gesto, abrir y cerrar
    ├── FullScreenWatcher.swift  Detecta la pantalla completa en la pantalla con notch
    ├── HotKey.swift             Atajo global ⌥Espacio
    ├── NotchModel.swift         Estado compartido y medidas de la interfaz
    ├── NotchShape.swift         Silueta con esquinas continuas
    ├── NotchView.swift          Interfaz en SwiftUI
    ├── LiveIndicators.swift     Barras de la música y anillo del Pomodoro, animados con Core Animation
    ├── MediaController.swift    Lo que suena: Música y selección de la fuente
    ├── UniversalNowPlaying.swift  Lo que suena en otras apps: lectura, órdenes y miniatura
    ├── SystemVolume.swift       Volumen del sistema con CoreAudio
    ├── FocusEngine.swift        Pomodoro, auto-ambiente y comprobación de la salida
    └── AmbientSynth.swift       Síntesis de lluvia y ruido marrón
```

Sin dependencias externas.

## Problemas frecuentes

**No aparece nada en el notch.**
Es lo normal en reposo: sin música sonando ni Pomodoro en marcha no se dibuja nada. Haz clic en el notch o pulsa ⌥Espacio. Si el Mac tiene la tapa cerrada con un monitor externo, no hay notch y el panel se oculta. Si hay algo sonando y aun así no se ve, puede que se ocultara con el gesto lateral (desliza de nuevo) o que estés a pantalla completa.

**No sale lo que suena en el navegador u otra app.**
Solo se reconoce lo que el propio macOS muestra en el Centro de control como «Ahora suena». Si ahí no aparece, MiNotch tampoco lo verá.

**Con Música no hay carátula o los botones no hacen nada.**
Con algunas canciones de emisoras, la carátula se descarga de los servidores de Apple: sin conexión no aparece. En lo demás, casi siempre es el permiso de Automatización. Revisa que MiNotch tenga activada «Música» en Ajustes del Sistema → Privacidad y seguridad → Automatización. Si no aparece en la lista, fuerza que se vuelva a preguntar y abre de nuevo la app:

```bash
tccutil reset AppleEvents local.minotch
```

**Después de recompilar vuelve a pedir permiso.**
Es normal con firma local: para macOS cada compilación es una app distinta.

**⌥Espacio ya no escribe un espacio de no separación.**
MiNotch reserva esa combinación mientras está abierta.

**⌥Espacio abre a la vez MiNotch y otra app (un lanzador, por ejemplo).**
macOS deja que varias apps registren el mismo atajo y entonces responden todas. Cambia el atajo de la otra app. El panel siempre se puede abrir con el ratón o desde el icono de la barra de menús → **Abrir el notch**.

**Auto-ambiente está activado pero no suena nada.**
Es la regla anti-biblioteca: con los altavoces internos del Mac (o una «Salida múltiple» que los incluya) nunca arranca solo. Conecta auriculares o elige otra salida, o enciende el sonido a mano.

**La barra de volumen está apagada.**
La salida de audio actual no permite cambiar el volumen desde el Mac (pasa con algunas pantallas HDMI y DAC USB). Se controla desde el propio dispositivo.

## Desarrollo

```bash
swift build              # compilación de depuración
./build.sh               # release + build/MiNotch.app
./build.sh install       # lo anterior + copia a /Applications y la abre
./build.sh dmg           # release + build/MiNotch.app + imagen de disco en build/ (no instala)
./Support/make-icon.sh   # regenera el icono si se cambia su dibujo
```

En compilaciones de depuración hay dos ayudas:

```bash
MINOTCH_PREVIEW=1 swift run                                 # datos de ejemplo; no lee lo que suena ni el volumen real
MINOTCH_PREVIEW=1 MINOTCH_SNAPSHOT=/tmp swift run           # guarda cada estado cerrado y el abierto en PNG y termina
```

Con solo las Command Line Tools las macros de SwiftUI (`@State`) no están disponibles. Por eso el estado local de las vistas va en objetos observables (`@StateObject`) y el modelo compartido usa `@Observable`, cuya macro sí está incluida.

Para repartir la app sin avisos de seguridad haría falta firmarla con un certificado Developer ID y notarizarla, lo que requiere el Apple Developer Program. No está montado todavía.

## Versiones

El proyecto sigue [versionado semántico](https://semver.org/lang/es/). Cada versión publicada lleva una etiqueta `vX.Y.Z` en git, y todos los cambios quedan anotados con su fecha en [CHANGELOG.md](CHANGELOG.md).

Mientras la versión mayor sea 0, cualquier versión puede cambiar el comportamiento sin previo aviso.

## Licencia

Publicado bajo la [licencia MIT](LICENSE): se puede usar, copiar, modificar y redistribuir libremente, conservando el aviso de autoría. Se ofrece tal cual, sin garantía.

Apple Music, MacBook y macOS son marcas de Apple Inc. Este proyecto no está afiliado a Apple.
