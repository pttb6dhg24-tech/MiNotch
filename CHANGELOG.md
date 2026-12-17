# Historial de cambios

Todos los cambios relevantes del proyecto se anotan aquí.

El formato sigue [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/) y las versiones, [versionado semántico](https://semver.org/lang/es/).

## [Sin publicar]

## [0.3.1] - 2026-12-17

### Corregido
- Con lo que suena fuera de Música (el navegador, Spotify…), al pausar las barras seguían moviéndose hasta 3 segundos: MiNotch preguntaba qué sonaba cada 3 s con el notch cerrado. Ahora el proceso auxiliar escucha los avisos del sistema y el notch se entera en unas décimas de segundo (medido: 0,28 s desde la orden). Mientras nada cambia no trabaja. Si esa vía no está disponible o se cae dos veces seguidas, MiNotch vuelve a preguntar cada pocos segundos como antes.

## [0.3.0] - 2026-12-15

### Añadido
- Las barras de la música se mueven mientras suena, del color de la carátula, como en el iPhone; en pausa se quedan como puntos. Con «Reducir movimiento», quietas.
- El anillo del Pomodoro avanza de forma continua en lugar de a saltos de un minuto.

### Cambiado
- Cuando no queda nada que enseñar, las alas se recogen dentro del notch y el contenido se encoge y se desenfoca antes de desaparecer; al aparecer, al revés. Antes se esfumaba de golpe.
- Al pausar la música, sigue en el notch 8 segundos antes de recogerse: pausar y reanudar ya no lo hace desaparecer y volver. Si se había ocultado todo con el gesto, sigue oculto.
- Las dos animaciones las ejecuta Core Animation en el servidor de ventanas: la app no trabaja en cada fotograma. Las barras van a 30 fotogramas por segundo y el anillo a unos pocos.

### Corregido
- Al pausar desde el notch, la música se veía parar, arrancar y volver a parar. Música avisa dos veces al cambiar de estado y el primer aviso aún lleva el estado anterior; el segundo puede tardar más de lo que se esperaba (hasta unos 230 ms). Ahora lo pedido desde el notch se mantiene hasta que la fuente lo confirma (o 5 s, si no llega).
- Con Música, el botón de reproducir/pausa ya no manda «alternar» sino el estado concreto (reproducir o pausar). Música ignora «reproducir» si llega antes de unos 0,3 s tras una pausa: con dos pulsaciones rápidas la segunda se perdía y el notch quedaba al revés de lo que sonaba. Ahora, si al segundo no ha confirmado, se le vuelve a pedir una vez (salvo que entretanto se haya cambiado desde fuera del notch, que entonces manda).
- Con algunas canciones de las emisoras de Apple Music no salía la carátula: no la llevan dentro, o la reciben más tarde, y AppleScript no tiene ninguna que dar. Ahora, en ese caso, se descarga de los servidores de imágenes de Apple, la misma dirección que Música anuncia al sistema, y solo si la canción coincide con la que suena. Además, la carátula que se lee por AppleScript se comprueba con el nombre de la canción, para no enseñar la de la anterior si Música aún no ha cambiado de pista.
- Una misma canción de Música tenía dos identidades según llegara por aviso o por AppleScript, así que al primer aviso tras arrancar o despertar parecía otra pista: la carátula se borraba y se volvía a cargar. Ahora ambas vías la identifican por título, artista y álbum.

## [0.2.0] - 2026-12-15

### Añadido
- Vista compacta en reposo, como la Dynamic Island: carátula e indicador con música; anillo de progreso y minutos que quedan con un Pomodoro; carátula y anillo con los minutos con las dos cosas.
- Gesto lateral sobre el notch (pulsar y arrastrar hacia un lado, o dos dedos en el trackpad) para elegir qué se ve en reposo: todo, solo la música, solo el Pomodoro o nada.
- Opción «Ocultar en pantalla completa» (pantalla completa de macOS), activada de serie.
- Al pasar el ratón el notch crece hacia los lados y un poco hacia abajo, con un contorno fino y una barra de agarre, para avisar de que reacciona; un clic lo despliega.
- Opción «Abrir al pasar el ratón», desactivada de serie, para recuperar la apertura de la 0.1.0.

### Cambiado
- El notch se abre con un clic rápido en lugar de al pasar el ratón, para que el gesto lateral funcione; pulsar y arrastrar no lo abre.
- El estado cerrado ya no cuelga por debajo del notch: la barra de 2 puntos del Pomodoro desaparece.
- El fin del Pomodoro se avisa en el propio anillo, también a pantalla completa.
- Con el notch cerrado, el Pomodoro despierta a la app una vez por minuto (cada segundo solo en el último minuto) en lugar de cada 15 segundos.

### Corregido
- Tras dormir el Mac, el Pomodoro se pone al día al despertar (y termina si acabó mientras dormía).

## [0.1.0] - 2026-12-15

Primera versión.

### Añadido
- Panel sobre el notch que no activa la app y, cerrado, deja pasar todos los clics a la barra de menús; se oculta si ninguna pantalla tiene notch.
- Apertura al dejar el ratón sobre el notch 0,15 s o con ⌥Espacio; cierre al sacar el ratón o hacer clic fuera.
- Alas laterales con mini carátula mientras suena algo y barra de 2 puntos bajo el notch durante un Pomodoro.
- Lo que suena en Música (canal nativo, sin sondeo) y en cualquier otra app (YouTube en el navegador, Spotify, pódcast), con anterior, reproducir/pausa y siguiente.
- Volumen del Mac sincronizado en tiempo real, con silencio.
- Lluvia y ruido marrón sintetizados en tiempo real, con fundido de entrada de 1,5 s y volumen propio.
- Pomodoro de 25 o 50 minutos y descanso de 5, con final silencioso.
- Auto-ambiente, desactivado por defecto; nunca suena por los altavoces internos del Mac, tampoco si se desconectan los auriculares a mitad de bloque.
- Opción «Abrir al iniciar sesión» en la barra de menús.
- `./build.sh dmg` para generar la imagen de disco de cada versión.

[Sin publicar]: https://github.com/pttb6dhg24-tech/MiNotch/compare/v0.3.1...HEAD
[0.3.1]: https://github.com/pttb6dhg24-tech/MiNotch/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/pttb6dhg24-tech/MiNotch/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/pttb6dhg24-tech/MiNotch/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/pttb6dhg24-tech/MiNotch/releases/tag/v0.1.0
