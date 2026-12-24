# Venule

[Español](README.es.md)

A Linux desktop app to look at your Kubernetes cluster. It opens on **Heartbeat**: how many replicas each workload has had ready, with the broken ones first. Click a workload to see its map (Ingress, Services and pods joined by lines), its heartbeat, its logs and its versions. Click a pod to see why it fails and its events.

![Heartbeat with an invented cluster](docs/heartbeat.png)

This version is read-only: it changes nothing in the cluster. It is written in [Blood](https://github.com/anomalyco/blood), a language in pre-alpha, so expect rough edges. The interface is in English and Spanish, following your system language.

![The map of a workload](docs/mapa.png)

![Events](docs/eventos.png)

## Fast

Measured with an invented cluster of 500 workloads and 3,000 pods, on 2 CPU cores and **without a graphics card**:

| | |
|---|---|
| Open and see 7 days of history | under 0.4 s |
| Open the full map of a workload | about 0.1 s |
| Scroll through 3,000 pods | under 0.1 s per step |
| Memory | about 210 MB |

No Electron and no browser: a single native binary of about 5 MB. Run `tools/bench.sh` to measure it yourself.

### Compared with Headlamp

Same PC (RTX 5070, KDE on Wayland), same kind cluster (28 pods), one 30-second run each, left idle:

| | Venule | Headlamp 0.46.0 |
|---|---|---|
| Memory, all processes | **204 MB** | 410 MB |
| Idle CPU, one core | 0.5 % | **0.1 %** |

Memory is PSS and leaves out video memory. Venule is read-only for now, while Headlamp does much more. Measure it yourself with `tools/compare.py`.

## Install

You need a 64-bit PC with AVX2 (Intel from 2013 on, or AMD Ryzen), a graphics card with Vulkan, and `kubectl`.

From this folder, without `sudo`:

```sh
./install.sh --check
./install.sh
```

The first command says which packages are missing and gives you the exact command to install them. The second downloads the rest (about 140 MB), compiles, and leaves Venule in the applications menu and in `~/.local/bin/venule`.

## Try it with an invented cluster

It touches no real cluster. It needs Python 3. From this folder:

```sh
PATH="$PWD/tools/fake:$PATH" ~/.local/bin/venule
```

The bottom left corner says `venule-demo`.

## Use it with yours

Venule uses the active `kubectl` context:

```sh
kubectl config current-context
~/.local/bin/venule
```

To change cluster, run `kubectl config use-context NAME` and open Venule again. If it finds `kubectl` or the cluster from the terminal but not from the applications menu, your `PATH` or `KUBECONFIG` is only set in the terminal: open it from there.

Everything works from the keyboard: arrows or `j` and `k`, Home, End and the page keys to move, Enter to open, Escape to go back, `/` to filter, and `Ctrl+K` to find any workload or section.

## Heartbeat

It needs no Prometheus and installs nothing in the cluster: Venule records it while it is open, also minimised.

- History starts the first time you open Venule. It keeps 7 days and shows the last 15 minutes, 1, 6 or 24 hours.
- Time with Venule closed, the PC suspended or the cluster not answering shows as a dotted gap, never as a zero.
- Point at one trace and all of them show that same instant.
- CronJobs show their runs. Nodes show their memory if the cluster has metrics-server; above 85 % a node is shown as failing.

**What is stored on your PC:** one text file per cluster in `~/.local/state/venule`, readable only by your user. It holds namespaces, the names of workloads, CronJobs and nodes, and their numbers. No images, labels, events or cluster address. It never leaves your PC, and you can delete it at any time.

## Operators

- **Installed:** operators from OLM, OLM v1 and Helm, with version, state and what they own. **Open panel** appears when an Ingress or Route leads to the operator's own pods, and **Project website** when the operator declares one. Both show the whole address before opening it in your browser.
- **Helm:** releases with their status, revision and date.
- **Custom resources:** CRDs by group and their objects, with the columns each definition brings.

Only `http` and `https` addresses are opened.

## Logs, events and versions

- **Logs:** all the pods of a workload merged by time, up to 20 at once. Search, filter, unfold JSON, copy and save. The last 50,000 lines or 32 MB stay in memory, and nothing goes to disk unless you press Save. Logs may hold passwords: check them before sharing.
- **Events:** for the whole cluster or one workload, warnings first, equal ones grouped.
- **Version history:** what changed in each version of a Deployment, StatefulSet or DaemonSet. Whatever looks like a secret is hidden, sometimes too eagerly. A password that nothing names, such as `mysql -pxxx`, would show.

## Read-only by design

- Venule never asks for the content of a Secret, and its proxy lets no Secrets path through. To list Helm releases it asks `kubectl` for a table with names and labels.
- It connects through its own `kubectl proxy`, which refuses to create, change or delete, even if your user can. Only the lists Venule uses, and pod logs, get through.
- If you lack permission for something, it says so and shows the rest.

**The remaining risk:** the proxy opens no port. It listens on a socket inside a folder only your user can open. A program already running as your user could read those same lists and logs, but it could also run your `kubectl`. Closing Venule closes the proxy. With the snap version of `kubectl`, the proxy may stay open if Venule dies suddenly: the [official one](https://kubernetes.io/docs/tasks/tools/) is better.

## Limits

- One cluster at a time.
- The map knows Ingress, not Gateway API yet.
- Tested with invented clusters, a real Kubernetes without nodes, and briefly a kind cluster. OLM has only been tried with invented data.

## Roadmap

- Gateway API in the map and in **Open panel**
- Healthy pod vs broken pod: what is different between them
- Network path from an address to the pod, and where it breaks
- Services, Ingress, storage, nodes and permissions sections
- Scale, restart, edit YAML and terminal, always showing the change first, with a read-only lock

## Uninstall

```sh
./install.sh --uninstall
```

The history stays in `~/.local/state/venule`, and what was downloaded to compile stays in `~/.blood`, `~/.cache/blood` and `~/.local/wgpu-native`. Delete them if nothing else uses them.

## Development

How to build, test and measure: [docs/desarrollo.md](docs/desarrollo.md). Code comments and developer docs are in Spanish.

## License

[MIT](LICENSE). Bundled fonts: see [NOTICE](NOTICE).
