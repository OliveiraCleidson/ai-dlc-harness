# Interações e efeitos

```sh
scripts/aidlc-ui list question --json
scripts/aidlc-ui test --suite interaction question --json
```

A família inclui estados sem gesto automatizado. Compare `cases` com os IDs que possuem `interaction`. A janela de teste registra em `LabIntents` a resposta tipada. No teste por Acessibilidade, decodifique o JSON de `lab-intent-0-value` como `ChatQuestionResponse` e compare com uma expectativa independente. Verifique ausência de envio durante revisão e ausência de segunda intenção ao confirmar.

| Cenário | Sequência e efeito |
| --- | --- |
| `question.multiple` | Escolher Outro oculta a observação opcional. Voltar a Relatório curto permite revisar sem a nota. Esperar apenas `format` com o valor exato selecionado. |
| `question.codex-fixture` | A observação permanece obrigatória. Verificar bloqueio quando vazia. Preencher Outro e Observação, revisar, enviar e comparar a resposta inteira com a fixture Codex. |
| `question.write-unknown` | Verificar a aparência do estado incerto. Usar a regressão de conversa para provar como se chega a ele. |
| `tool-app.inspect` | Conferir handshake, recusa da ação desconhecida e uma única inspeção autorizada no painel sintético. |

Verifique também os efeitos proibidos. Um botão desabilitado deve impedir o envio. Uma sugestão deve alterar o rascunho sem disparar o turno. Uma decisão de chat não pode ser interpretada como aprovação formal. Quando o gesto tiver efeitos externos, conte as escritas na fronteira do transporte além das intenções visíveis. O coletor pode descartar uma duplicata que outro adaptador deixaria passar.
