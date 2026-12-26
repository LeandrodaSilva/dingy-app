# Central de operações do Dingy

Toque no avatar do computador no canto superior esquerdo da lista de conversas. A central mostra os agentes ativos, as aprovações pendentes e as tarefas do quadro concluídas no dia local. O histórico de cada agente vem do servidor. O histórico de ações da central guarda até 300 registros locais e não é um registro imutável.

## Projetos e tarefas

1. Abra **Novo projeto** e escolha os agentes. Atribuir etapas, ler notas e receber o resultado anterior são permissões independentes, inicialmente desativadas.
2. Em **Nova tarefa**, escolha o projeto e escreva as instruções. Use **Editar** para reordenar ou excluir etapas. Uma condição vazia permite a etapa. Uma condição preenchida exige que o último resultado contenha o texto indicado, ignorando maiúsculas e minúsculas.
3. Abra a tarefa em **A fazer**. Confira o destinatário e o texto antes de enviar. A atribuição automática compara as palavras da instrução com nome, cargo e descrição dos agentes livres. A sugestão de modelo usa a família do modelo, complexidade e recursos do provedor atual. A troca altera a conversa e exige confirmação. Os preços reais devem ser conferidos com o provedor.
4. Se todas as etapas restantes tiverem destinatários disponíveis e nenhuma encaminhar resultados, é possível revisar os destinatários e executar a sequência. Mantenha a tela do fluxo aberta e o app em primeiro plano. Cada etapa aguarda a resposta ao envio identificado. Uma condição pode pular uma etapa. A saída usada na próxima etapa tem até 8 mil caracteres. Encaminhar resultados exige revisão individual.
5. Mover uma tarefa entre as colunas permite desfazer a última movimentação durante a sessão. Parar de acompanhar um envio não interrompe o agente. Uma mensagem enviada, ação de ferramenta ou revogação já executada não pode ser desfeita pelo quadro.

Projetos, notas, quadro, fila e rascunhos ficam neste iPhone por conexão, em arquivos com proteção completa do iOS e fora do backup. Remover a conexão ou receber uma recusa de autenticação apaga os dados locais. Parear novamente com outro token também descarta a fila anterior. As notas autorizadas passam a fazer parte das conversas que as receberam. Revogar acesso vale para os próximos envios.

## Uso offline e notificações

Na central, abra **Fila de envio e conversas offline**. As opções de guardar trechos e enfileirar mensagens são independentes. Os trechos das últimas 20 conversas visitadas ficam disponíveis para leitura por 24 horas. São até 30 trechos de texto por conversa. Texto comum pode conter dados sensíveis. Cartões de credenciais e anexos ficam fora do cache.

Os rascunhos de texto são locais. A fila aceita até 100 mensagens de texto simples, cada uma com até 64 KiB. A reconexão verifica o destino e reaproveita o identificador do envio. Se a resposta se perder, use **Tentar novamente** na fila. A confirmação no histórico distingue aceitação e enfileiramento pelo servidor. Para ver a execução, abra a conversa.

O resumo opcional das 9h usa o horário do aparelho e mostra a data da última atualização. O iOS pode repetir essa última foto dos contadores até o próximo uso do app. Ao abrir a central, os números refletem o estado da conexão.

Em **Ajustes**, ative os alertas com o app fechado em uma conexão HTTPS ou Tailscale. A revisão de uma aprovação abre o aplicativo, confere a solicitação pendente e requer autenticação local. O sistema pode usar Face ID, Touch ID ou código do aparelho. Siri e Atalhos oferecem a central e a criação de tarefas. O atalho de nova tarefa pode ser atribuído ao Botão de Ação. No iOS 18 ou posterior, adicione o controle de nova tarefa à Central de Controle.

## Servidor, orçamento e entrega

- Use o servidor atualizado. Uma conta administrativa pareada diretamente por rota protegida pode revogar sessões, remover permissões de ferramentas e editar limites. O pareamento pelo aplicativo de desktop mantém as restrições próprias dele.
- O orçamento por modelo agrega todos os agentes com o mesmo identificador de modelo. Zero significa sem limite. Os períodos seguem UTC. Por padrão, o servidor limita execuções sem supervisão. Selecione **Todas** para incluir ações iniciadas por uma pessoa. Um turno em andamento pode exceder o limite. Sem preços de referência, use tokens.
- O servidor preserva limites por modelo quando um cliente antigo omite o campo `models` em `PUT /api/usage/caps`. Um objeto vazio explícito os remove.
- Gere o projeto com XcodeGen. Habilite Push Notifications para `com.leandrodasilva.dingy` e use perfis compatíveis. O ambiente Debug usa sandbox e o Release usa produção. Configure as chaves apenas no serviço de envio conforme [o guia do serviço](../cloudflare/control-plane/README.md). Configure o tópico, os ambientes aceitos e a credencial de instalação. Confira a confirmação do registro em Ajustes.
- As verificações locais de dependências usam `pnpm audit` e `pnpm audit --prod`. Os alertas do GitHub seguem a revisão e a base de dados do próprio serviço. Reavalie o painel depois de integrar a alteração ao ramo principal.

## Validação em hardware

1. No macOS, rode `swift test` e `xcodegen generate` na pasta `ios`. O fluxo em `.github/workflows/ios.yml` também executa os testes de responsividade no simulador quando enviado ao GitHub.
2. Em um iPhone, compare a versão anterior e a nova em Release com a mesma frota e o mesmo brilho, carga e rede. Meça dez minutos na lista e dez em uma conversa com o Instruments, usando Time Profiler e Energy Log. Anote engasgos, tempo de CPU, memória, estado térmico e queda de bateria. MetricKit depende dos relatórios que o iOS entrega.
3. Teste uma chamada com a continuação em segundo plano ligada e desligada. Verifique o indicador de microfone e o encerramento ao desligar. Teste alertas de aprovação, pergunta, conclusão e falha com a tela bloqueada e sem conexão de eventos. O iOS controla a entrega após encerramento forçado.
4. Em dados de teste, cancele a autenticação e confirme que nenhuma ação sensível foi enviada. Troque o computador ativo com uma mensagem offline pendente, volte ao destino original e verifique um único envio. Revogue a sessão e confirme a remoção dos dados locais quando o aparelho voltar a se conectar.
