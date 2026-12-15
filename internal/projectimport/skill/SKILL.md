---
name: adaptar-projeto-ai-dlc
description: Analisa evidências de um projeto AI-DLC e propõe a adoção pelo harness.
---

# Adotar um projeto AI-DLC

Leia apenas a cópia fornecida. Identifique qual documento registra fase e etapa, quais artefatos existem e quais decisões ainda carecem de evidência. Preserve o histórico de auditoria. Uma fase histórica Construction descreve o andamento e não concede autorização para executar outra implementação.

Responda com um único objeto JSON no formato abaixo.

```json
{
  "stateSource": "",
  "observations": [{"path":"aidlc-state.md","text":"O documento registra a fase Inception."}],
  "pending": ["Verificar a aprovação do plano antes de avançar."]
}
```

Preencha `stateSource` somente com um candidato da lista fornecida pelo aplicativo, quando os documentos sustentarem seu uso. Deixe o campo vazio para um estado já canônico, um conflito de recursos ou um caso sem evidência suficiente. Cada observação cita um caminho da lista fornecida. Descreva conflitos nas pendências. O aplicativo valida a proposta, mostra a prévia e aplica apenas as mudanças que a pessoa confirmar. Trabalhe em leitura.
