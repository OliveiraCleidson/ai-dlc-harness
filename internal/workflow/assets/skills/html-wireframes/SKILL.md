---
name: html-wireframes
description: Prototipa jornadas de interface do AI-DLC em HTML e CSS estáticos para revisão humana em Application Design.
---

# Protótipos HTML no AI-DLC

## Workflow Planning

Depois de confirmar os requisitos, identifique telas novas, mudanças de navegação, formulários e estados relevantes de interface. Registre a evidência e proponha Application Design com um protótipo de baixa fidelidade. Se propuser dispensar uma revisão que se aplica, explicite a justificativa e peça confirmação.

## Application Design

1. Esboce a jornada principal e, quando fizerem parte dos requisitos, estados vazios, de erro, carregamento e confirmação. Priorize hierarquia, rótulos e decisões da pessoa. Use HTML semântico, controles simulados, bordas simples e poucas cores.
2. Salve `aidlc-docs/inception/application-design/prototype/index.html`. Use uma seção por tela ou estado, com `id` único. Conecte as seções com links como `href="#detalhe"`, incluindo a volta. Mantenha foco visível e ordem natural de tabulação. Consulte `example.html` ao lado para ver uma jornada com três telas.
3. Use CSS inline ou `styles.css` e imagens estáticas locais na mesma pasta, com caminhos simples. Mantenha cada arquivo em até 1 MiB e a pasta em até 64 entradas. Use links internos e estado simulado. O visualizador desativa scripts, navegação externa e envio de formulários.
4. Em `application-design.md`, associe telas e estados aos requisitos e registre o roteiro de revisão. Salve `visual-review.json` na mesma pasta:

```json
{
  "version": 1,
  "requirements": ["RF-01"],
  "requiresUI": true,
  "reason": "RF-01 inclui uma jornada de lista, detalhe e confirmação.",
  "diagrams": ["diagrams/fluxo.excalidraw"],
  "prototype": "prototype/index.html"
}
```

Use somente caminhos para arquivos criados. Em backend sem interface, use `requiresUI: false`, omita `prototype` e explique a aplicabilidade em `reason`. Use `diagrams: []` quando a mudança couber em uma revisão escrita e registre o motivo. Mantenha `requirements` com as referências reais.

Marque o estágio como **Application Design** e o status como **Awaiting approval** em `aidlc-docs/aidlc-state.md`. Aguarde aprovação explícita antes de implementar. Quando a pessoa pedir ajustes, mantenha a revisão aberta. Preserve o marcador exato que o harness enviar após a aprovação em uma linha própria de `aidlc-docs/audit.md`.
