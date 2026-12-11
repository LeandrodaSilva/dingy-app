# OpenMausBot no Firebase (Google Cloud), com login Google só para você

Este diretório coloca o OpenMausBot 100% na nuvem, dentro do seu projeto Firebase:

| Peça | Onde roda |
|---|---|
| Login | **Firebase Authentication** (provedor Google). O servidor confere o token do Firebase e só aceita o e-mail em `OWNER_EMAIL`. Qualquer outra conta Google recebe 403. |
| Servidor + agentes (Claude Code, Codex) | Uma VM do **Compute Engine** no mesmo projeto (Ubuntu 24.04, Docker), com HTTPS automático (Caddy + Let's Encrypt). |
| Imagem | Construída pelo **Cloud Build** a partir deste repositório e guardada no **Artifact Registry**. |
| Dados | Disco da VM (volume Docker `data`), com **snapshot diário** guardado por 7 dias. |

Por que uma VM e não Cloud Run ou Firebase Hosting: o servidor mantém processos longos (os agentes, um navegador
Chrome), guarda estado em SQLite no disco e usa streaming de eventos. Cloud Run desliga a CPU fora das requisições e
não tem disco persistente adequado para SQLite, e as rewrites do Firebase Hosting cortam conexões em 60 s.

## Passo a passo

### 1. No console do Firebase (uma vez)

1. Crie o projeto em <https://console.firebase.google.com> (ou use um existente) e mude para o plano **Blaze**
   (a VM exige faturamento ativo).
2. **Authentication → Vamos começar → Sign-in method → Google → Ativar → Salvar.**

Só isso. O script cria o app Web do Firebase, pega a API key e adiciona o domínio do servidor aos domínios autorizados.

### 2. Rodar o deploy

No [Cloud Shell](https://shell.cloud.google.com) (já tem `gcloud` logado) ou numa máquina com o `gcloud` autenticado:

```sh
git clone -b claude/tender-babbage-n35kc4 https://github.com/LeandrodaSilva/dingy-app.git
cd dingy-app
PROJECT_ID=seu-projeto-firebase OWNER_EMAIL=seu.email@gmail.com ./deploy/firebase/deploy.sh
```

Leva uns 20 minutos (a maior parte é o build). No fim aparece o endereço, por exemplo
`https://34-95-10-20.sslip.io`. Abra, clique em **Entrar com Google** e escolha a sua conta.

Variáveis opcionais:

| Variável | Padrão | Para quê |
|---|---|---|
| `REGION` / `ZONE` | `southamerica-east1` / `southamerica-east1-b` | Onde ficam a VM, a imagem e o IP (São Paulo). |
| `MACHINE_TYPE` | `e2-standard-2` (2 vCPU, 8 GB) | Mais bots trabalhando ao mesmo tempo pedem mais memória (≈700 MB por bot ativo). |
| `DISK_GB` | `50` | Disco da VM. |
| `DOMAIN` | `<ip>.sslip.io` | Um domínio seu. Crie antes um registro A apontando para o IP estático `openmausbot-ip`. |
| `FIREBASE_API_KEY` | lida do app Web do projeto | Para usar um app Web específico. |
| `SKIP_BUILD=1` | — | Só reaplica a configuração, sem reconstruir a imagem. |

### 3. Conectar os agentes

Depois de entrar, vá em **Settings → AI → Providers**: "Sign in to Claude" (abre o login da Anthropic e você cola o
código de volta) e/ou "Connect ChatGPT" para o Codex. Os logins ficam salvos no disco da VM e sobrevivem a reinícios e
atualizações.

## Atualizar

Rode o mesmo comando de novo. Ele reconstrói a imagem a partir do código atual e reinicia o servidor; os dados ficam.

## Trocar ou adicionar quem pode entrar

O e-mail autorizado é `OWNER_EMAIL`. Para trocar, rode o deploy de novo com outro valor (`SKIP_BUILD=1` para ser
rápido). Enquanto o login Google estiver ligado, o login por código de e-mail fica desligado.

## Segurança

- O servidor só escuta em `127.0.0.1` e em sockets dentro do container; a internet só chega pelo Caddy, e toda
  requisição que passa por ele precisa de uma sessão.
- A sessão só é criada depois que o servidor valida o ID token do Firebase: assinatura do Google, projeto
  (`aud`/`iss`), validade, provedor `google.com`, e-mail verificado e presente na lista (`server/google-sign-in.ts`).
- O Firebase pode registrar outras contas Google que tentarem entrar (aparecem em Authentication → Users), mas elas
  nunca recebem sessão no servidor.
- Acesso de emergência (se o login Google falhar): gere um link de pareamento de dentro da VM:

  ```sh
  gcloud compute ssh openmausbot --zone southamerica-east1-b --project SEU_PROJETO \
    -- sudo docker compose -f /opt/openmausbot/compose.yaml exec omb openmausbot pair
  ```

  Abra o link que ele imprime (troque `127.0.0.1:8799` pelo seu domínio).

## Custos aproximados (São Paulo)

VM `e2-standard-2` ligada 24 h ≈ US$ 60–70/mês, disco de 50 GB ≈ US$ 7/mês, IP estático em uso: sem custo extra além do
IP externo da VM (≈ US$ 3/mês), snapshots cobram pelo que mudar. Firebase Auth com login Google é gratuito nesse volume.
Os modelos (Claude/Codex) são cobrados pelas suas próprias contas.

## Problemas comuns

- **`Could not create a Firebase web app`**: o projeto do Google Cloud ainda não é um projeto Firebase. Adicione o
  Firebase a ele no console.
- **`Firebase Authentication is not set up yet`**: faça o passo 1.2 e rode de novo.
- **Cloud Build sem permissão para enviar a imagem**: dê o papel *Artifact Registry Writer* à conta de serviço que o
  Cloud Build usa (Cloud Build → Configurações).
- **Popup do Google fecha com `auth/unauthorized-domain`**: o domínio não está em Authentication → Settings →
  Authorized domains. Rodar o deploy de novo adiciona.
- **Ver logs do servidor**:
  `gcloud compute ssh openmausbot --zone southamerica-east1-b -- sudo docker compose -f /opt/openmausbot/compose.yaml logs -f omb`
