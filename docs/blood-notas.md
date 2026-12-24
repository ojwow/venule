# Notas de Blood

Lo que ha hecho falta saber en la práctica con Blood 0.0.19. Para el resto: `blood guide language`, `blood guide ui`, `blood show NOMBRE` y `blood map --sig 'std.sync.Channel*'`.

## Nombres y tests

- La entrada de `blood run` es *namespace* + función, no la ruta del archivo. `tools/proxy_probe.blood` lleva `namespace venule.probe` y se ejecuta con `venule.probe.main`.
- Para que un test llame a una función sin prefijo, `X_tests.blood` declara el mismo `namespace` que `X.blood`.
- Un nombre sin resolver en un test también hace fallar `blood check` del paquete entero.
- `blood test UN_ARCHIVO_tests.blood` puede fallar al enlazar (`__blood_heap_allocs: TLS definition … mismatches`) si ese archivo no usa ni la ventana ni archivos. Con otro archivo de tests al lado, o con todos, funciona.
- Un `struct Map` propio tapa el `Map` de la biblioteca, y el error no lo dice: «this target takes 0 type arguments». Con uno propio hay que escribir `std.Map`.
- El nombre de un test cuenta como definición: `test "ago"` junto a `fn ago` falla con `duplicate_definition`.

## Sintaxis

- `namespace` es palabra reservada. Un campo con ese nombre se escribe `r#namespace`, al declararlo y al usarlo (`d.r#namespace`).
- No hay `let mut`: `let` ya es modificable. Los parámetros se leen; si se modifican o se consumen, `mut` o `move`, también al llamar.
- El último argumento de cierre va fuera del paréntesis: `f(a) { mut g, move msg => ... }`. Lo que devuelve es su última línea (`move cmds`).
- `"${g.ticks}"` con llaves para campos. `"$g.ticks"` imprime `g` y luego el texto `.ticks`.
- `try { a()?.b()? } catch { e => "Error: $e" }` funciona si solo puede salir un tipo de error.
- `a?.b` no es encadenado opcional: es un `return` anticipado y solo vale en una función que devuelva `Option`. Para leer structs anidados: `let x = a ?? Tipo {}` (con todos sus campos `= .None`).
- Un `f32` entero se interpola con decimal: `"${b.x}"` da `16.0`, no `16`.
- `??` solo desenvuelve: `Option ?? Option` no compila.
- Lo que se saca de un elemento de un `for` con `??` es una vista: para guardarlo fuera del bucle, `.clone()` (si no, `view_escapes`).
- `(xs: [f32; 3])` no se puede escribir dentro de una expresión: los tipos van en un `let`. Y un carácter como `'k'` toma su tipo del sitio donde va: `'k'.to_u32()` no compila.
- `@derive(std.arena.Ordinal)` numera las variantes de un `enum`; sirve para recorrerlas en un test (`every_text`).
- `"""` abre un bloque de varias líneas. Para JSON en una línea, `r#"..."#`, que no interpola. Las `str` no tienen `+`.

- En una condición, un cierre va entre paréntesis o antes, en un `let`: `if xs.any { x => ... } { ... }` no se lee. Y un cierre no se puede guardar en una variable: solo pasarlo directamente.
- `[a, b]` sin tipo es un array fijo, sin `.view_of()`. Con `let xs: Vec<T> = [a, b]` ya lo tiene.

- Un tipo de cierre no puede decir con qué falla (`fails E` solo reenvía). Para pasar una función que falla, que devuelva `Result`: `rows_of(bodies) { body => try parse_jobs(body) }`.
- Un patrón no puede ser un rango (`'0'..='9'`): se escribe `_ if c >= '0' && c <= '9'`.
- `match try f() { ... }` no se lee: el resultado va antes en un `let`, y luego `match move got`.
- Si un paquete que ya traía otra dependencia pasa a ser directo, hay que quitar su `Grant` de `package.blood` («exceeds its package.blood edge»).

- Un `str` vale donde se pide `[u8]`: no hay `.bytes()` ni `as_bytes`.
- Un cierre con `mut` (`retain`, `with_value_mut`) no se puede llamar sobre un elemento de un `Vec`: `xs[i].retain { ... }` falla con «a mut argument that is not a place». Se saca a una función que recibe `mut`. Igual si hay un cierre dentro de otro.
- `for x in mut m.values_view_mut()` no compila; `m.for_each_mut { clave, mut x => ... }`, sí.

- En una cadena `r#"..."#`, `$$` son dos dólares; en una normal, uno.
- `if a is .Some(x) { x.clone() }` sobre lo que devuelve un `get_view` da otra vista: para quedárselo, `.to_owned()`.
- `try f()` guarda un solo tipo de fallo en un `Result`. Si `f` puede fallar de dos formas: `let x: Option<T> = try f()`.

## JSON

- Con `@derive(std.Json)` las claves desconocidas se ignoran; un campo `Option` ausente o `null` es `.None`. Un `null` en un campo que no es `Option` falla aunque tenga valor por defecto.
- Un `provide { std.sys.SystemFs }` va en el `test`; la función auxiliar que lee declara `needs { std.sys.Fs }`. La ruta es relativa a la raíz del paquete.

## Tareas y canales

- `fork { ... }` devuelve una tarea lineal: hay que consumirla con `join_ok()` o `cancel()`. `let _ = fork { ... }` no compila (`linear_not_consumed`).
- Un `fork` solo lee lo que captura. Para que use algo modificable, como el proxy, `std.sync.Mutex.new(move x)` y dentro `m.with { mut x => ... }`; al final, `Mutex.into_inner`.
- `let (a, b) = all { f()?, g()? }` va a la vez y ya propaga el primer error: un `?` detrás de la llave no compila. Con un fallo corta las demás, y el error que propaga es el de la primera que falla por orden de escritura, también si solo falló porque la cortaron: por eso `fetch_allowed` no falla si `std.tasks.scope_cancelled()`.
- El canal también es lineal: `std.sync.Channel.release(move ch)` al final. Dentro de un `scope`, el `fork` lo usa sin `share()`.
- `scope` espera a sus tareas al salir. Con `cancel()` tras cerrar la ventana, un GET pendiente se corta enseguida: probado cerrando al segundo con una respuesta de 5 s.
- `Task.cancel` y `CancelToken.cancel` **no** despiertan a una tarea parada en `send()` o `recv()`, aunque `blood guide concurrency` diga que sí: el `scope` se queda esperando para siempre. Sí funcionan cerrar el canal, y `recv_timeout`, `try_send` y `std.tasks.sleep` en trozos cortos (`worker.blood`).
- **`Task.cancel` corta el `scope` entero**, no solo esa tarea: las hermanas también ven `scope_cancelled()`. Para acabar solo una, que mire algo suyo, como un canal cerrado.
- Un `struct` con un canal dentro no se puede capturar en un `fork` («must be Shareable»), aunque el canal suelto sí. Un `Mutex` con un `Vec` dentro, sí (`Scribe`).
- Para probar un disco lleno, una capa de `std.sys.Fs` que falla en `write_all` y deja pasar lo demás con `..` (`FullDisk`).
- Para sacar el valor de un `Result<T, _>` que se queda uno: `let .Ok(x) = move r else { return }`. Con `match move f() { .Ok(x) => guardar(move x) }` puede salir `view_escapes`.
- En los tests, `http.Client.Stub` y `std.tasks.PoolTasks` no traen reloj: hay que añadir `std.sys.Clock.Live`.
- Un cierre que se usa dentro de un `scope` con `fork` no puede llevar `assert` (`std.test.Asserts` no es `Shareable`): la función auxiliar devuelve lo que ha visto y el test lo comprueba fuera.
- `std.sync.Mutex` también es lineal: al final, `let _ = std.sync.Mutex.into_inner(move m)`.
- Un `fork` dentro de un `for` no puede usar la variable del bucle (`live_view`). Para lanzar varias tareas iguales, `all { f(.A), f(.B) }`, que además las corta todas al cancelar la suya (`run_lists`).
- El estado de la ventana tampoco puede llevar un `std.sync.Shared`: es lineal y `ui` pide que se pueda tirar. Lo que la ventana les deja a las tareas va en `Scribe`.
- Para cortar un grupo de tareas y seguir con otra cosa: `let _ = race { espera_a_que_cambie(), trabajo() }`. La primera que acaba corta a la otra con todo lo que cuelgue de ella. `scope_token()` solo vale escrito dentro de un `scope`, y el `fork` que lo usa no se puede consumir después («view_escapes»).
- Para lanzar tareas según van haciendo falta: `Vec.new_linear<std.tasks.Task<(), std.tasks.NoError>>()` y `push_linear(fork { f() })`, donde `f` no usa la variable del bucle: coge su trabajo de un `Mutex`. Al final, `Vec.drain_with(move tareas) { move t => Task.join_ok(move t) }`.
- `std.sys.Env`, como `std.sys.Unix`, no puede llegar a un `fork`: lo que haga falta de él se lee antes.
- En la ventana, siempre `try_recv()`. Con `recv()` se congela.

## Direcciones

- `std.url.domain_to_ascii` convierte los puntos raros y pone punycode, pero no pasa las letras de ancho completo (`ｅ`) a las normales, aunque su ayuda diga que sigue UTS #46. Tampoco rechaza `*`, `$` ni paréntesis: hay que mirar las letras después (`plain_host`).

## Ventana

- `on` solo corre cuando llega un mensaje, así que el primer `.Tick` hay que ponerlo a mano. `ui.run` no deja hacerlo; se abre con `ui.Window.open` + `ui.Scene.new`, se lanza con `ui.dispatch_with` y se sigue con `sh.run_with`. Ejemplo completo en `run_window`, en `main.blood`.
- Todo mensaje redibuja la ventana entera, también los que no cambian nada: no hay forma de evitarlo desde `on`. Por eso los ticks van más espaciados cuando no se espera nada (`on`, en `app.blood`).
- `cmds.after` no se puede cancelar. Para adelantar un tick se pide otro con un número nuevo y el viejo, al llegar, no pide el siguiente.
- El cierre `on` de `ui.run` y `Window.run_with` no puede usar servicios (`needs`), por ejemplo `std.sys.Clock`: el compilador lo rechaza con `block_expand` y señala otra línea. Hay dos salidas: no usar servicios ahí (el tiempo se lee con `std.perf.now_ns()`, que no los necesita) o usar `ui.app.run`, que sí lo admite pero añade la dependencia `ui.app` y tampoco devuelve el estado.

- Los cierres de `run_with`, `input_with` y demás tampoco modifican variables de fuera (`block_expand` otra vez): lo que cambie va en el estado. Y el estado no puede ser `linear`.
- Un `v.on_input` que use algo de fuera no compila dentro de un cierre que se pasa a una función propia que lo reenvía («a closure is second-class», y señala el cierre de fuera). Se arregla sacándolo a una función con nombre (`draw_filter`).
- El desplazamiento de `v.list` lo lleva la aplicación: con filas iguales basta calcular un `ui.ListAt` (`list_window`). La rueda llega por `v.on_input` a la fila bajo el ratón, y lo que devuelve `.Pass` no pasa al `on_input` de fuera.
- `v.scroll` guarda su desplazamiento por dentro y la aplicación no puede leerlo ni cambiarlo. Para moverlo desde el teclado, un `v.list` de un solo elemento con `top: -desplazamiento` (el mapa).
- No hay posiciones absolutas: en un `v.stack`, cada hijo es un `v.col` con el margen izquierdo y superior que toque.
- Un `v.canvas` tira sin avisar los trazos a partir del 256; en los tests, `slab.v.decl.canvases[i].dropped`.
- `Input.Focus` no hace nada con una fila que queda fuera de la vista. Para seguir la lista con el teclado: cambiar el desplazamiento y pedir `cmds.focus(id)` en el mismo mensaje.
- No hay puntos suspensivos automáticos: un texto que no cabe salta de línea. `fit` lo mide con `v.measure_text` y lo acorta.
- `ui` 0.0.19 no compone las teclas muertas en Linux: `´` y `e` dan `e`. La `ñ` y lo que salga de una sola tecla sí funcionan.
- Si a la letra del sistema le falta un símbolo (`✗ ↻ ✓`), `ui` solo lo busca en DejaVu Sans o, si no está, en Noto Sans.

- **Control es `cmd`.** En Linux, `ui` entrega la tecla Control como `Mods { cmd: true }`, no como `ctrl`. Un test que mande `ctrl` pasa igual y en la ventana no ocurre nada: solo se ve con `xdotool` (`ctrl()`, en `shell.blood`).
- `cmds.focus(id)` a algo que aún no se ve, o que tapaba una capa, solo funciona con un `button_box` o con `on_input`. A una fila con solo `on_click` no, aunque el tabulador sí llegue.
- `on` no sabe dónde está el foco. Para devolverlo luego, quien lo tiene lo dice al enviar el mensaje (`key_input`).
- `Window.upload_image` admite 256 imágenes y no se puede llamar desde `on`. Para cambiar de tema con la ventana abierta: `cmds.quit()`, cambiar lo que haga falta, `scene.quit = false` y otra vez `run_with`. No se pierde ni el foco (`run_window`).
- `v.on_key` detrás de una caja con `on_click` no llegó a saltar en los tests con las flechas; las mismas teclas en su `v.on_input`, sí (`tab_input`).
- Un texto `.Hug` dentro de una columna sin ancho sale cortado con «…» aunque quepa: dale el ancho, `.Fixed(w)`.
- En `Ctx.cubic_bezier` los guiones (`dash_period`) empiezan de nuevo en cada uno de los trozos en los que parte la curva. Para una línea discontinua regular, trazos sueltos (`Curve.dashes`).
- **`ui` no dibuja el foco si no se le pide:** hay que poner en el estilo `focus_for` con el identificador del propio control. El anillo sale por fuera y del color del texto del último `set_theme`. Donde no contrasta (menú granate): `border_w`, `border` transparente y `pressed_border` (`side_control`). Pero un borde transparente se pinta igual, y en cajas grandes se nota en la CPU en reposo: en las filas y en el mapa, `focus_for` va en una caja de dentro que deja sitio al anillo.
- Todo lo que lleva `on_click` u `on_input` es una parada del tabulador, también un fondo que solo cierra o que solo recoge la rueda, y no hay forma de evitarlo. Se rodea cogiendo el tabulador en los extremos (`side_input`, `option_input`) o en toda la capa (`draw_finder`). `on_input` ve las teclas antes que `v.key`.
- Una `Scene` no se puede clonar en un test: salta `heap_budget_exceeded`.
- Los colores se mezclan en lineal y no como en el navegador: un negro a la mitad tapa bastante menos. Hay que buscar otra transparencia (`Theme.veil`).
- `Window.font_features` no hace nada en Linux: no hay cifras de ancho fijo (`tnum`) con la letra normal.

- `v.paint_text` pinta texto en su sitio dentro de una caja, sin crear nodos ni parar el tabulador: para miles de renglones. No parte ni acorta, y en los tests está en `slab.v.decl.paint_texts`, no en los nodos.
- Copiar al portapapeles necesita la ventana (`Window.clipboard_write`), así que desde `on` es como el tema: `cmds.quit()`, copiar y otra vez `run_with`.
- Un `match` o un `if` no admiten detrás una llamada con cierre, como `match m.with { ... } {`: el resultado va antes en un `let`.
- `v.memo(clave, sello) { ... }` repite lo dibujado mientras no cambie el sello, también los `paint_rect` y los lienzos `canvas_static`. El sello tiene que llevar todo lo que mira el cierre: tema y tamaño también.
- `v.paint_rect` dibuja detrás de los hijos de la caja y no tiene el límite de los lienzos. Se ajusta a píxeles enteros: una línea de 1,6 puntos ocupa dos píxeles.
- En un test, el reloj de `State` salta al primer mensaje: `on` lee el monótono de verdad. Si importan las horas, `s.now_ns = std.perf.now_ns()` antes de la primera respuesta.

## HTTP

- `http.ClientFetch` no sabe usar un socket Unix. `http.UpstreamTarget.Unix` existe, pero en 0.0.19 solo lo lee `http.parse_upstream_target`: nadie se conecta con él. Lo que sirve es `std.sys.Unix.connect` y `http.HttpStream.open_fd`, con `http.TlsNone` (`UnixClient`, en `socket.blood`).
- `std.sys.Unix` no es `shareable`: una capa de `http.Client`, que sí lo es, no lo puede pedir en su `needs`. Se pone dentro, con `provide { std.sys.Unix.Live }`.

- `HttpStream.next_chunk` da el cuerpo según llega. Con `idle_ms: 0` y `total_ms: 0` espera lo que haga falta, y cancelar su tarea la corta en el momento.

## Procesos

- `child.read_stdout_within(mut bytes, ns)` trae solo un trozo de la tubería en cada llamada. Para vaciarla hay que repetir hasta que no llegue nada.
- Una tubería capturada que nadie vacía para al hijo cuando se llena, también la de errores. `child.try_wait()` dice si ha acabado sin esperarlo.
- `std.perf.now_ns()` se para con el PC suspendido; para saber la hora hace falta `std.sys.Clock`.
- `std.sys.Stdio` no tiene `println`; sí `eprintln` y `write_out`.
- Un enlace simbólico dentro del paquete hace fallar `blood check` («a load reads only a package's own regular files»).

## Compilar ui en Linux

Blood protege la compilación de C de los paquetes descargados, y eso choca con `ui` 0.0.19:

- **Cabeceras:** solo acepta las del sistema, las del propio paquete y las del prefijo del compilador. Por eso `wgpu-cc` vive en `~/.local/wgpu-native/bin`, junto a `include/`. En otra carpeta falla con «is outside package root».
- **Ensamblador en línea:** está prohibido, y `ui` lo usa para declarar sus bibliotecas («GNU-style inline assembly is disabled»). Con `-U__ELF__`, `ui` toma su propia alternativa sin ensamblador y `wgpu-cc` enlaza las bibliotecas. La prohibición sigue activa.
- Si el error solo dice «cannot link native test», `blood build` suele dar el detalle.
