# Contratos de apresentação entre Go e Swift

Parta da mesma entrada nos dois lados. [question-v1.json](../../../../apps/macos/tests/Presentation/Contracts/question-v1.json) define o caso básico e respostas inválidas. [codex-question-v1.json](../../../../apps/macos/tests/Presentation/Contracts/codex-question-v1.json) alimenta o Lab e o [App Server simulado](../../../../apps/macos/tests/codex-app-server-fixture.py).

1. Confira [ChatQuestions.swift](../../../../apps/macos/AIDLC/Conversations/ChatQuestions.swift) e os adaptadores [Codex](../../../../internal/agents/chat_questions.go) e [ACP](../../../../internal/agents/acp_questions.go). Compare versão, ID, turno, campos, opções, obrigatoriedade, ação, valores e limites em bytes. Valide a forma efetivamente serializada. Teste um valor permitido e ao menos uma recusa relevante.
2. Diferencie o ID público da pergunta, o ID do RPC e o turno. Na integração, confira a correlação entre eles. Teste turno antigo, campo ausente ou excedente, duplicidade e comando que mistura `questionResponse` com outra intenção. O helper deve recusar o comando misto sem consumir a resposta válida seguinte.
3. Verifique os dois consumidores e a fronteira do app. Execute na raiz para resolver os JSONs. Use o grupo Go completo quando a mudança alcançar o leitor de comandos ou outras partes do helper.

```sh
apps/macos/tests/verify-headless.sh storage conversation
go test -race -count=1 ./internal/agents -run 'TestNative'
apps/macos/tests/verify-onboarding.sh --codex-fixture
```

O filtro Go cobre somente nomes compatíveis. Para mudanças Go, complete com `go test -race ./...` e `go vet ./...`. A fixture gráfica cobre o percurso Codex. Para um formulário ACP, confira aceitação, recusa, cancelamento e conversão de booleanos no adaptador correspondente. Identifique explicitamente qualquer parte sem prova gráfica ou de provedor real.
