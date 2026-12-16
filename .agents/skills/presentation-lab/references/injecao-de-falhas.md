# Injeção de falhas na entrega e no histórico

Execute `apps/macos/tests/verify-headless.sh storage conversation`. Consulte `verifyNativeQuestions` e `verifyQuestionReceiptPersistenceRetry` em [ConversationRegression.swift](../../../../apps/macos/tests/ConversationRegression.swift). Use banco, transporte e diretórios descartáveis. Preserve o perfil e os arquivos do usuário.

**Separe entrega e persistência.** `written` indica escrita na conexão do agente. O sucesso da tarefa e a gravação do recibo local são confirmações distintas. Verifique as decisões em [ConversationViewModel.swift](../../../../apps/macos/AIDLC/Conversations/ConversationViewModel.swift) e a leitura em [ChatHistoryStore.swift](../../../../apps/macos/AIDLC/Conversations/ChatHistoryStore.swift).

| Falha induzida | Resultado a conferir |
| --- | --- |
| Reserva local indisponível | Nenhuma resposta ao agente. A UI deve permitir corrigir enquanto o pedido permanecer válido. |
| Confirmação perdida depois de reservar | Reabrir a reserva como `uncertain`. Nunca despachar a resposta durante a leitura do histórico. |
| Banco indisponível brevemente após `written` | O estado de entrega permanece confirmado. A persistência passa de `saving` a `saved` após recuperar acesso. |
| Banco indisponível por quatro segundos após `written` | Esgotadas as tentativas, conferir `written` com persistência `failed`. Restaurar o banco, mudar de conversa e voltar no mesmo ViewModel. Acionar **Tentar salvar recibo** duas vezes. Esperar `saved` e reler `written` do banco. |

No roteiro de quatro segundos, o transporte deve manter dois comandos no total, o prompt e a resposta. O teste Swift chama o método de repetição. Para provar que o botão aparece e funciona, exercite também a janela e procure o identificador `chat-question-receipt-retry-<id>` ligado à mensagem correta.

**Limite da recuperação.** Uma nova instância antes da gravação pode ver `uncertain` porque o resultado confirmado ainda reside na memória do ViewModel anterior. Compare com uma nova leitura após o salvamento. Trocar de conversa no mesmo modelo e encerrar o processo são ensaios distintos.
