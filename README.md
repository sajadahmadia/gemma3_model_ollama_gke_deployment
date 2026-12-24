<!-- Gemma 3 (1B) on GKE Autopilot with Ollama, behind Google login. -->

# Gemma 3 on GKE with Ollama

Run Google's open model **Gemma 3 (1B)** on your own cloud infrastructure, and
put a real chat website in front of it — secured with Google login.

The model runs inside a [GKE Autopilot](https://cloud.google.com/kubernetes-engine/docs/concepts/autopilot-overview)
cluster using [Ollama](https://ollama.com/). An [Open WebUI](https://github.com/open-webui/open-webui)
chat page sits in front of it, published on a real domain and protected by
Google's Identity-Aware Proxy (IAP), so only people you allow can use it.

Live demo: **[openllm.space](https://openllm.space)** — it asks for a Google
login first, and access is invite-only (allowlist), so you will hit a login wall
unless you have been added.

## How it works

```
Internet
   │
   ▼
HTTPS Load Balancer   (the public door, with HTTPS)
   │
   ▼
IAP                   (the guard: "show your Google account first")
   │
   ▼
Open WebUI            (the chat website people see)
   │
   ▼
Ollama / Gemma        (stays private inside the cluster)
```

Only the UI is public. The model stays hidden inside the cluster — the UI talks
to it privately.

## What's in this repo

| File | What it does |
|---|---|
| `gke_setup.sh` | Creates the Autopilot cluster and deploys the model |
| `gke_teardown.sh` | Deletes the cluster |
| `gemma-deployment.yaml` | Ollama + Gemma deployment, storage, and internal service |
| `k8s/ingress-stack.yaml` | The public stack: Open WebUI, HTTPS, IAP, and the load balancer |
| `docs/iap-setup.md` | Step-by-step guide to the public, login-protected setup |
| `ollama_chat.py` | Minimal Python client (one answer) |
| `ollama_stream.py` | Minimal Python client (streaming answer) |

## Quickstart (model only)

You need the [gcloud CLI](https://cloud.google.com/sdk/docs/install) and
`kubectl`, and a Google Cloud project. Edit `PROJECT_ID` and `REGION` at the top
of `gke_setup.sh` to match yours.

```bash
bash gke_setup.sh
```

This creates the cluster, deploys Ollama, and pulls `gemma3:1b`. Wait until the
pod is `Running`.

### Test it from your laptop

Open a port to the internal service (local `11434` → service `8000`):

```bash
kubectl port-forward svc/llm-service 11434:8000
```

Then, in another terminal, run one of the Python clients. They use the OpenAI
SDK and talk to Ollama's OpenAI-compatible API:

```bash
uv sync          # or: pip install openai
uv run ollama_chat.py
uv run ollama_stream.py
```

## Going public (chat UI + Google login)

To turn this into a real website behind Google login — custom domain, HTTPS, and
IAP — follow the full guide:

**→ [docs/iap-setup.md](docs/iap-setup.md)**

It covers the static IP, the OAuth client, Open WebUI, the managed HTTPS
certificate, and who is allowed in. The manifests it describes are in
`k8s/ingress-stack.yaml`.

## Cost

GKE Autopilot charges for the CPU and memory your pods ask for. Right-sized for
the 1B model, this is roughly **~$120/month** if it runs all day — the model pod
is most of the bill. You can scale it to zero when you are not using it; see the
cost and "save money" sections in [docs/iap-setup.md](docs/iap-setup.md).

A bigger model (`4b`, `12b`, `27b`) needs a GPU, which is a much larger jump.

## Teardown

```bash
bash gke_teardown.sh
```

This deletes the cluster. If you set up the public stack, also delete the Ingress
and release the static IP first — the load balancer and IP keep costing money
until you remove them (see the teardown section in the IAP guide).

## Credit

Based on Google's codelab
[Deploying open models on GKE](https://codelabs.developers.google.com/codelabs/production-ready-ai-with-gc/5-deploying-agents/deploying-open-models-gke).
