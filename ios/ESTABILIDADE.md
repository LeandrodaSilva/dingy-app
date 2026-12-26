# Dingy iOS — estabilidade e desempenho

A revisão partiu de `a12ddfe`. O teste com 50 agentes simulados preservou a ordem dos 10 mil eventos e o cursor final. O pico por entrega caiu 96%. A medição conta eventos por lote e não estima graus de temperatura, consumo de bateria ou quadros por segundo.

| Cenário | Antes | Após a revisão |
| --- | --- | --- |
| Consumidor parado por 300 ms durante uma rajada de 10 mil eventos | 10 mil eventos na mesma entrega | Máximo de 400 em cada uma das seis execuções após a revisão final |
| Falha com texto e raciocínio em andamento | Ambos permaneciam na tela | Ambos descartados |
| Sequência repetida numa reconexão | Podia repetir trechos e notificações | O app ignora eventos já aplicados e aceita lacunas e eventos sem número |
| 100 revisões locais submetidas na mesma passagem pela fila principal | Cada edição agendava uma gravação | No teste, a primeira e a última foram gravadas. Apenas a última liberou o envio |
| Uma mensagem sem confirmação | A próxima da mesma conversa podia ultrapassá-la | A conversa aguarda nova tentativa ou remoção. As demais continuam |

O limite de 400 vale para o agrupador na configuração padrão. Ele pausa a leitura ao encher quatro janelas ou acumular duas capturas de tela. O transporte tem uma fila separada de oito eventos. Um evento de mais de 8 MiB encerra o fluxo e força nova sincronização. Esses limites não constituem um teto de memória para o processo.

## Verificação executada em Linux

| Conjunto | Resultado |
| --- | --- |
| Swift 6.1.2 em Release, subconjunto portátil de CompanionCore, incluindo benchmarks | 254 testes passaram |
| Servidor, filas, permissões, orçamentos, idempotência e notificações | 356 testes passaram |
| Servidor, entrega de eventos e reconexão | 43 testes passaram |
| Serviço de notificações, com serviços externos simulados | 39 testes passaram |
| Repetição de 19 testes de estabilidade e fluxo | Cinco rodadas sem falhas, excluídas do total |
| Verificações estáticas | Sintaxe de 280 arquivos Swift, tipos TypeScript, oxlint em cinco arquivos e git diff --check passaram |
| Auditoria do pnpm | Nenhuma vulnerabilidade conhecida reportada nas 1.345 dependências analisadas |

Os 692 testes abrangem os conjuntos acima. Para executar o subconjunto Swift em Linux, foi usado um pacote temporário com os arquivos portáteis, o parser SSE, os tipos de destino e a função de formatação do host extraídos das fontes. Os testes dependentes de Combine, UIKit e demais frameworks Apple ficaram fora dessa contagem.

Em verificações separadas, um cliente simulado e arquivos temporários exercitaram restauração de rascunhos, gravação antes do envio, 50 retomadas, reutilização do identificador de envio, cancelamento e exclusão. Um transporte em memória exercitou a rejeição de abertura inválida, eventos acima do limite e a entrega ordenada de 300 eventos. A proteção de arquivos do iOS foi omitida nesse ensaio. Uma conversa com o motor de testes do servidor isolado chegou a `settled` e a resposta apareceu no histórico. O ambiente temporário foi encerrado.

## Pontos para validar na Apple

A tentativa de executar o pacote integral com `swift test` foi interrompida na importação de CoreGraphics. A análise de sintaxe não valida os tipos da interface. Ainda faltam compilação no Xcode, testes no simulador e medições em aparelho físico. Não houve publicação no TestFlight.

1. No macOS, dentro de `ios`, executar `swift test` e `COMPANION_BENCH=1 swift test -c release`. Gerar o projeto com `xcodegen generate` e executar `ResponsivenessUITests` no simulador. O fluxo Dingy iOS no GitHub já inclui o pacote e esses testes de interface.
2. Em contas de teste, alternar entre dois computadores durante autenticação, upload, edição de rascunho e envio. Repetir o pareamento com uma credencial diferente e confirmar que uma resposta atrasada da sessão anterior não altera a nova.
3. Bloquear e desbloquear o iPhone durante uma gravação. Interromper a rede antes da confirmação e alternar Wi-Fi e celular. Conferir a ordem, a ausência de duplicatas no histórico e o descarte dos dados locais após revogação. Uma tarefa salva sem modelo aprovado exige remover a pendência e revisar a etapa antes do reenvio.
4. Comparar builds Release da base e desta revisão no mesmo iPhone, com brilho, rede, carga e temperatura inicial semelhantes. Executar três rodadas de dez minutos com a mesma carga de conversas, digitação e rolagem. Usar Instruments para registrar pausas da interface, CPU, memória, energia e estado térmico. Verificar também chamadas, alertas APNs e retomada após segundo plano.
