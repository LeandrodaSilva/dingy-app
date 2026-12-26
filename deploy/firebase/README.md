# Publicar só a web no Firebase Hosting

Em **Actions → Firebase Web → Run workflow**, selecione a branch `main`. O workflow manual só executa o build web e, conforme a opção, verifica ou publica no Hosting. Não chama o deploy do Cloud Run nem depende dos jobs de iOS, Android, Electron ou da suíte geral.

| Modo | Efeito |
| --- | --- |
| `build` | Compila com Node 24, pnpm e Vite. Gera o artefato `dingy-web` por sete dias. Não usa credenciais Google. |
| `verify` | Faz o build, valida a identidade Google, o site e as permissões de leitura e publicação. Não cria uma versão no Hosting. É a opção padrão. |
| `publish` | Repete a verificação, executa `firebase deploy --only hosting` e confere se a página inicial, o login, o painel lateral e o JavaScript publicado correspondem ao artefato. |

Um PR com alterações web executa apenas o build. Quando o provedor federado está configurado, um push web na `main` verifica o acesso real ao Hosting. O workflow publica automaticamente somente quando `FIREBASE_WEB_AUTO_DEPLOY` vale `true`. O deploy preexistente do Cloud Run continua com seu próprio gatilho. A execução manual de **Firebase Web** permite publicar apenas a interface.

## Preparação única

1. Confirme no console Firebase que o Hosting está ativo e o site pertence ao mesmo projeto do serviço Cloud Run `omb`. Use um site dedicado ao Dingy. A publicação substitui o conteúdo do site escolhido. Ative as APIs Firebase Hosting, Firebase Management, Cloud Resource Manager, IAM Credentials e Security Token Service.
2. Configure as variáveis em **Settings → Secrets and variables → Actions → Variables**. O workflow usa Workload Identity Federation, como o deploy do Cloud Run. Não requer `FIREBASE_TOKEN`, chave JSON, lista de e-mails ou credenciais do app no build.
3. Conceda à conta de deploy a função `roles/firebasehosting.admin` no projeto e confirme que ela pode ler o projeto Firebase. A identidade federada do GitHub precisa de `roles/iam.workloadIdentityUser` nessa conta. Para a conta dedicada, restrinja a federação ao repositório e à referência `refs/heads/main`. O job de publicação solicita `id-token: write`. A credencial temporária fica fora de `dist`.
4. Configure o [servidor](../cloudrun/README.md) com o mesmo site e publique essa revisão de compatibilidade uma vez. Adicione os domínios do site em **Firebase Authentication → Settings → Authorized domains** e confirme que o provedor Google está ativo. No primeiro uso, mantenha a publicação automática desligada.
5. Execute `verify`. Se passar, execute `publish`. Abra `https://SITE.web.app/pair`, autentique com uma conta permitida, recarregue e teste o recebimento de uma resposta. O teste automático das páginas públicas não confirma um login real. Para reverter a interface, use o histórico de versões do Hosting.

| Variável do repositório | Uso |
| --- | --- |
| `GCP_PROJECT` | ID do projeto Google Cloud e Firebase já usado pelo Cloud Run. |
| `GCP_REGION` | Região do serviço `omb`. Padrão `us-central1`. Use uma região compatível com os rewrites do Hosting. |
| `GCP_WIF_PROVIDER` | Nome completo do provedor federado. |
| `GCP_FIREBASE_DEPLOY_SA` | E-mail da conta dedicada ao Hosting. Se ausente, o workflow usa `GCP_DEPLOY_SA`. |
| `FIREBASE_HOSTING_SITE` | ID do site existente, sem domínio ou protocolo. Obrigatório para publicar. Para verificação sem essa variável, o CI identifica o site apenas se o projeto tiver exatamente um. A identificação nunca autoriza uma publicação. |
| `FIREBASE_WEB_AUTO_DEPLOY` | Opcional. Use `true` para publicar alterações web enviadas à `main`. |

## Dependências em execução

O Hosting serve `dist`. As rotas de API, o descritor do servidor e os webhooks são encaminhados ao serviço existente, sem fixar uma revisão. A publicação é independente, mas as conversas e o login precisam da API. Não há servidor, bancos ou credenciais no artefato.

Quando `FIREBASE_HOSTING_SITE` está definido, o deploy do Cloud Run passa `OMB_FIREBASE_HOSTING_SITE` ao servidor. O Hosting só encaminha o cookie `__session`. A mudança do nome do cookie pode exigir um novo login no endereço direto do Cloud Run. O servidor aceita os dois domínios HTTPS exatos do site, `SITE.web.app` e `SITE.firebaseapp.com`. Sem a variável, mantém a configuração original.

O modo Firebase usa lotes curtos de eventos HTTP e retoma pelo último cursor aplicado. Isso evita depender de WebSockets ou de uma conexão infinita através do Hosting. Requisições dinâmicas do Hosting têm limite de 60 segundos. Recursos que exigem WebSockets ou requisições mais longas devem usar o endereço direto do Cloud Run.

## Verificação local

Na raiz do repositório, com Node 24 e pnpm 10.33.0, execute

```sh
pnpm install --filter . --frozen-lockfile --ignore-scripts
node --test deploy/firebase/*.test.mjs
NODE_OPTIONS=--max-old-space-size=6144 pnpm build:web
FIREBASE_HOSTING_SITE=demo-dingy node deploy/firebase/hosting.mjs
npx --yes firebase-tools@16.0.1 emulators:start --only hosting --project demo-dingy
```

Em outro terminal, valide os arquivos servidos com

```sh
node --input-type=module -e 'import { smoke } from "./deploy/firebase/smoke.mjs"; await smoke("http://127.0.0.1:5000")'
```

O emulador não cria um serviço Cloud Run. O projeto fictício serve para verificar os arquivos estáticos e a seleção das rotas. Os testes de IAM usam respostas simuladas. A comprovação das permissões reais ocorre no modo `verify`.
