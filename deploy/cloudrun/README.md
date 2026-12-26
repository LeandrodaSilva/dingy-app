# OpenMausBot no Cloud Run (projeto Firebase)

Um serviço Cloud Run que escala a zero, com login Google (Firebase Authentication) e só os emails de
`OMB_SIGNIN_EMAILS` autorizados. Recursos que precisam de VM (computadores, desktop remoto) ficam
desligados (`OMB_DISABLE_COMPUTERS=1` na imagem).

## Como funciona

- **Uma instância no máximo**, `min-instances=0`: sobe com a primeira requisição (web, desktop, webhook
  ou o agendador) e desliga ~15 min depois do último uso. Com a CPU sempre ligada enquanto a instância
  existe, turnos e rotinas continuam rodando entre as requisições.
- **Dados**: o disco do Cloud Run some quando ele desliga. `entrypoint.sh` restaura `/data` do bucket
  `gs://<projeto>-omb-state-<região>` (montado em `/mnt/state`) na partida e salva de volta a cada 30 s e no
  `SIGTERM`. Os SQLite são copiados com o backup online do SQLite, nunca abertos no bucket. Um
  desligamento abrupto pode perder até 30 s.
- **Rotinas**: o Cloud Scheduler chama `/api/health` a cada 30 min (`OMB_WAKE_SCHEDULE`) para acordar
  o serviço.
- **Login**: a página `/pair` mostra "Continuar com o Google". O servidor confere o token do Firebase
  (assinatura do Google, projeto, email verificado) e a lista `OMB_SIGNIN_EMAILS`, depois emite a
  própria sessão. Com o Google ligado, o login por código de email fica desligado.

## Primeira vez

1. Instale as CLIs: `brew install --cask google-cloud-sdk`, depois `gcloud auth login`.
2. Plano **Blaze** no projeto (Cloud Run, Build e Scheduler exigem cobrança ativa).
3. Firebase Console → Authentication → Sign-in method → habilite **Google**.
4. Firebase Console → Configurações do projeto → Seus apps → adicione um app Web e copie `apiKey`.
5. `cp deploy/cloudrun/.env.example deploy/cloudrun/.env` e preencha.
6. `deploy/cloudrun/deploy.sh --setup` (ativa as APIs, cria o registro de imagens e o bucket).
7. `deploy/cloudrun/deploy.sh` (build + deploy). Ele imprime a URL `https://omb-….run.app`.
8. Firebase Console → Authentication → Settings → Authorized domains → adicione o host dessa URL.

## Uso

- **Web**: abra a URL, clique em "Continuar com o Google".
- **App desktop (Electron)**: o Google não permite login dentro de janelas embutidas. Entre pela web,
  gere um link de pareamento (Settings → Remote access / conectar dispositivo) e cole no app em
  **＋ → Connect to another computer**.
- **Engines**: depois do primeiro login, conecte Claude/Codex em Settings → AI. O login dos engines
  fica em `/data` e é salvo no bucket como o resto.

## Testar o container localmente (OrbStack)

```sh
docker build --target server --build-arg ENGINES="@anthropic-ai/claude-code" -t omb-server .
docker build -f deploy/cloudrun/Dockerfile --build-arg BASE=omb-server -t omb-cloudrun .
mkdir -p /tmp/omb-state && docker run --rm --name omb-cr -p 8080:8080 \
  -v /tmp/omb-state:/mnt/state -e OMB_STATE_DIR=/mnt/state \
  -e OMB_SIGNIN_EMAILS=you@gmail.com -e OMB_FIREBASE_API_KEY=… -e OMB_FIREBASE_PROJECT_ID=… \
  omb-cloudrun
```

`docker stop omb-cr` simula o desligamento; rode de novo e os dados voltam de `/tmp/omb-state`.

## Firebase Hosting

Para publicar só a interface sem reconstruir a imagem, siga o [guia do Firebase Web](../firebase/README.md). O servidor precisa receber o ID do site em `OMB_FIREBASE_HOSTING_SITE` uma vez para reconhecer os cookies e as origens do Hosting.
