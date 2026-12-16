# Replay e recuperação de sessão

```sh
scripts/aidlc-ui replay transcript.interrupted --step 6 --json
scripts/aidlc-ui replay transcript.interrupted --step 7 --json
scripts/aidlc-ui test --suite replay --json
```

O número de passos representa o comprimento do prefixo, começando em zero. Em [PresentationReplay.swift](../../../../apps/macos/PresentationLab/PresentationReplay.swift), o modelo de conversa real trabalha com [TransportFixture](../../../../apps/macos/tests/Presentation/TransportFixture.swift).

- Após o envio, há uma escrita. A chegada de texto parcial seguida da queda conserva esse conteúdo.
- Ao retomar no passo 6, a segunda tentativa está pronta. No passo 7, a tentativa antiga envia `ANTIGO`. O texto do usuário e a resposta parcial permanecem, o marcador não aparece e continua havendo apenas uma escrita.
- Compare o primeiro marco divergente, incluindo conexão, mensagens, escritas e tentativas. A suíte compara execução contínua, cada prefixo reconstruído e seu próximo passo.

Para ampliar o replay, entregue os eventos pelo transporte com o índice da tentativa. Injete tempo e dados determinísticos. Registre efeito proibido, por exemplo, uma segunda escrita após reconectar. Para o caso de falha no SQLite, siga [injeção de falhas](injecao-de-falhas.md). A trajetória lógica do replay não verifica a posição da rolagem ou o foco em janela.
