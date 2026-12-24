# Venule

[English](README.md)

Una aplicación de escritorio para Linux para ver tu clúster de Kubernetes. Al abrir ves **Latido**: cuántas réplicas ha tenido listas cada carga, con lo roto primero. Al pinchar una carga ves su mapa (Ingress, Services y pods unidos con líneas), su Latido, sus logs y sus versiones. Al pinchar un pod ves por qué falla y sus eventos.

![Latido con un clúster inventado](docs/heartbeat.png)

Esta versión solo lee: no cambia nada en el clúster. Está hecha en Blood, un lenguaje en fase prealfa, así que puede fallar. Está en español e inglés, según el idioma de tu sistema.

Solo pide lo que estás mirando y lo actualiza cada 5 segundos. La ventana sigue respondiendo aunque el clúster tarde.

![El mapa de una carga](docs/mapa.png)

![Eventos](docs/eventos.png)

## Rápida

Medido con un clúster inventado de 500 cargas y 3.000 pods, con 2 núcleos y **sin tarjeta gráfica**:

| | |
|---|---|
| Abrir y ver 7 días de historial | menos de 0,4 s |
| Abrir el mapa entero de una carga | unos 0,1 s |
| Moverse por 3.000 pods | menos de 0,1 s por paso |
| Memoria | unos 210 MB |

Sin Electron ni navegador: un solo binario nativo de unos 5 MB. Mídelo tú con `tools/bench.sh`.

### Comparada con Headlamp

El mismo PC (RTX 5070, KDE en Wayland), el mismo clúster de kind (28 pods) y una medida de 30 segundos cada una, sin tocarlas:

| | Venule | Headlamp 0.46.0 |
|---|---|---|
| Memoria, todos los procesos | **204 MB** | 410 MB |
| CPU en reposo, de un núcleo | 0,5 % | **0,1 %** |

La memoria es PSS, sin la de la gráfica. Venule por ahora solo lee, y Headlamp hace mucho más. Mídelo tú con `tools/compare.py`.

## Instalar

Hace falta un PC de 64 bits con AVX2 (Intel de 2013 en adelante o AMD Ryzen), una tarjeta gráfica con Vulkan y `kubectl`.

Desde esta carpeta, sin `sudo`:

```sh
./install.sh --check
./install.sh
```

La primera orden dice qué paquetes faltan y te da la orden exacta para instalarlos. La segunda descarga lo demás (unos 140 MB), compila y deja Venule en el menú de aplicaciones y en `~/.local/bin/venule`.

## Probarlo con un clúster inventado

Hazlo primero: no toca ningún clúster. Necesita Python 3. Desde esta carpeta:

```sh
PATH="$PWD/tools/fake:$PATH" ~/.local/bin/venule
```

Abajo a la izquierda pone `venule-demo`.

## Usarlo con el tuyo

Venule usa el clúster activo de `kubectl`. Mira cuál es y ábrelo:

```sh
kubectl config current-context
~/.local/bin/venule
```

El nombre del clúster sale abajo a la izquierda. Para cambiar de clúster, usa `kubectl config use-context NOMBRE` y vuelve a abrir Venule.

Si desde el menú de aplicaciones no encuentra `kubectl` o el clúster, pero desde la terminal sí, es que tu `PATH` o tu `KUBECONFIG` solo están puestos en la terminal. Ábrelo desde ahí.

También funciona con el teclado: flechas o `j` y `k`, Inicio, Fin y las de página para moverse, Intro para abrir, Escape para volver y `/` para filtrar. `Ctrl+K` busca cualquier carga o sección.

## Latido

La primera pantalla enseña cuántas réplicas ha tenido listas cada carga, con lo roto delante. No hace falta Prometheus ni instalar nada en el clúster: lo apunta Venule mientras está abierta, también minimizada.

- El historial empieza la primera vez que abres Venule. Se guardan 7 días y se ven los últimos 15 minutos, 1, 6 o 24 horas.
- Los ratos en que Venule estaba cerrada, el PC suspendido o el clúster sin contestar salen como huecos con puntos, nunca como un cero.
- Al pasar el ratón por un trazo, todos enseñan ese mismo instante. Con el teclado: flechas izquierda y derecha sobre una fila (con mayúsculas, más despacio) y Escape para volver a ahora.
- De los CronJobs salen sus ejecuciones, y de los nodos, la memoria, si el clúster tiene metrics-server. La raya de puntos de un nodo es el 85 %: por encima sale con fallos.

**Lo que se guarda en tu PC:** un archivo de texto por clúster en `~/.local/state/venule` (o en `XDG_STATE_HOME/venule`), que solo puede abrir tu usuario. Lleva namespaces, nombres de cargas, de CronJobs y de nodos, y sus números. Ni imágenes, ni etiquetas, ni eventos, ni la dirección del clúster. No sale de tu PC. Puedes borrarlo cuando quieras: Venule empieza otro. Al lado puede haber una copia que acaba en `.antes`: la deja cuando iba a olvidar casi todo de golpe, por si era el reloj del PC el que estaba mal.

Si abres dos Venules con el mismo clúster, escribe una sola; al cerrarla sigue la otra. Si no se puede escribir en esa carpeta, Latido funciona de memoria y lo dice.

## Operadores

En el menú, tres pantallas que solo piden datos mientras están abiertas:

- **Instalados:** los operadores de OLM (ClusterServiceVersion), de OLM v1 (ClusterExtension) y las versiones de Helm que han creado recursos propios. Cada uno dice su versión, cómo está y cuántos recursos tiene. **Abrir panel** sale si un Ingress o una Route de su namespace lleva a sus propios pods o a los de algo que ha creado (lo dice al desplegar la fila), y **Web del proyecto**, si el operador da alguna. Los dos enseñan la dirección entera antes de abrirla en tu navegador. Si falta un botón, despliega la fila: dice dónde se ha mirado.
- **Helm:** lo instalado, con su estado, su revisión y cuándo cambió. El chart y su web están dentro del Secret de Helm, que Venule no abre, así que no salen.
- **Recursos propios:** los CRD por grupo, cuántos objetos hay de cada uno y de qué operador son, solo si los datos lo dicen. Al abrir uno salen sus objetos con las columnas que trae su definición.

Solo se abren direcciones `http` y `https`. Las que llevan un usuario delante, letras invisibles u otro esquema se enseñan, pero no se abren. Un sitio con letras que no son ASCII sale en punycode (`xn--…`). Hace falta `xdg-open`.

## Logs

En el menú, Observar, Logs: escribe una carga o un pod y pulsa Intro. De una carga salen todos sus pods mezclados por hora, hasta 20 a la vez, y los nuevos se van sumando.

- Al subir se para, y un botón dice cuántas líneas nuevas hay. Fin vuelve al directo.
- `/` o Ctrl+F busca; Intro y mayúsculas con Intro van de una coincidencia a otra. También se pueden ver solo las coincidencias o solo los errores.
- Una línea de JSON lleva un `+`: al pulsarlo, o con la flecha derecha, se despliega.
- Con el ratón o con mayúsculas y las flechas se seleccionan líneas, y Ctrl+C las copia. Copiar, sin nada seleccionado, copia lo que se ve.
- Venule tiene en memoria las últimas 50.000 líneas o 32 MB, y dice cuántas ha descartado. De una línea de más de 16 KB enseña el principio.

**Al disco no va nada** salvo que pulses Guardar. Entonces deja un archivo en tu carpeta de descargas, que solo puede abrir tu usuario y nunca pisa otro. En un log puede haber contraseñas: míralo antes de compartirlo.

## Eventos e Historial de versiones

- **Eventos:** los de todo el clúster o los de una carga, con los avisos primero. Los iguales van juntos, con las veces que los ha contado el clúster.
- **Historial de versiones:** qué cambió en cada versión de un Deployment, un StatefulSet o un DaemonSet, y cuál está en marcha. Lo que parece un secreto no se enseña, solo que ha cambiado. A veces oculta de más, por ejemplo una dirección con «key» en el nombre. Una contraseña que nada nombra, como `mysql -pxxx`, sí se vería.

## No cambia nada

- Venule solo hace peticiones de lectura, y nunca pide el contenido de un Secret. Su proxy no deja pasar ninguna ruta de Secrets. Para saber qué hay instalado con Helm, que guarda ahí sus versiones, le pregunta a `kubectl` por la tabla con sus nombres y etiquetas, solo con las pantallas Instalados o Helm abiertas.
- Se conecta con un `kubectl proxy` propio que rechaza crear, modificar y borrar, aunque tu usuario pueda. Tampoco deja leer nada que Venule no use: solo pasan las listas de cargas de trabajo (Deployments, StatefulSets, DaemonSets, Jobs, CronJobs y autoescalado) y sus versiones (ReplicaSets y ControllerRevisions), pods, nodos y su uso, Services, Ingress, eventos, los recursos propios de los operadores y los logs de los pods.
- Si no tienes permiso para ver algo, lo dice y enseña el resto. Si no puedes ver los deploys de todo el clúster, enseña los del namespace de tu contexto de `kubectl` y lo avisa arriba. Si ese contexto no tiene namespace, prueba con `default`.

**El riesgo que queda:** el proxy no abre ningún puerto. Escucha en un socket dentro de una carpeta que solo puede abrir tu usuario, así que ni desde la red ni desde otro usuario del PC se llega a él. Un programa que ya se ejecute con tu usuario sí podría leer esas mismas listas y los logs (los Secrets no), pero ese programa también puede usar tu `kubectl`. Al cerrar Venule, el proxy se cierra y la carpeta se borra.

Con el `kubectl` de snap, el proxy puede quedarse abierto si Venule muere de golpe. Es mejor el [oficial](https://kubernetes.io/docs/tasks/tools/).

## Si algo falla

Venule sigue enseñando los últimos datos que llegaron, con su hora.

- **«Tu sesión del clúster ha caducado»**: vuelve a iniciarla en la terminal como siempre. Venule lo reintenta cada 5 segundos, no hace falta cerrarlo.
- **«Se ha cortado la conexión con kubectl»**: su `kubectl` ha terminado. Cierra Venule y vuelve a abrirlo.
- **«kubectl no ha podido abrir la conexión»**: detrás va lo que ha dicho `kubectl`. Suele ser un contexto que ya no existe.

## Límites

- El mapa y las versiones son de Deployments, StatefulSets y DaemonSets.
- El mapa conoce Ingress, pero todavía no Gateway API.
- Se ha probado con clústeres inventados, con un Kubernetes de verdad sin nodos y, poco rato, con uno de kind. OLM solo se ha probado con datos inventados.
- Un clúster a la vez.
- Un deploy que acabas de escalar hacia arriba sale roto unos segundos, hasta que arrancan sus pods nuevos.
- Si un deploy tiene muchos pods, el mapa junta los sanos en una sola caja.

## Lo que viene

- Gateway API en el mapa y en **Abrir panel**
- Pod sano frente a pod roto: en qué se diferencian
- El camino de red desde una dirección hasta el pod, y dónde se corta
- Secciones de Services, Ingress, almacenamiento, nodos y permisos
- Escalar, reiniciar, editar YAML y terminal, siempre enseñando antes el cambio, con un candado de solo lectura

## Desinstalar

```sh
./install.sh --uninstall
```

Quita Venule, el compilador que preparó en `~/.local/wgpu-native/bin` (si no lo has cambiado) y los restos de una instalación a medias. El historial de Latido se queda en `~/.local/state/venule`; si no lo quieres, borra esa carpeta. Lo que se descargó para compilarlo se queda en `~/.blood`, `~/.cache/blood` y `~/.local/wgpu-native`. Si no lo usas para nada más, puedes borrar esas tres carpetas.

## Desarrollo

Cómo compilar, probar y medir: [docs/desarrollo.md](docs/desarrollo.md).

## Licencia

[MIT](LICENSE). Las letras incluidas tienen la suya: [NOTICE](NOTICE).
