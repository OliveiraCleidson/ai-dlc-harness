---
name: excalidraw-diagrams
description: Modela decisões técnicas do AI-DLC com diagramas Excalidraw editáveis, vinculados a requisitos e revisados em Application Design.
---

# Diagramas Excalidraw no AI-DLC

## Workflow Planning

Leia os requisitos confirmados. Prefira Excalidraw quando um desenho ajudar a decidir responsabilidades, dependências, integração, estados ou dados. Registre a decisão e quais requisitos ela cobre no plano. Preserve a visualização Mermaid de Workflow Planning.

## Application Design

1. Escolha a vista pela dúvida a resolver. Use fluxo para caminhos e falhas, sequência para chamadas e retornos, estados para transições e relações de dados para entidades e cardinalidades.
2. Salve uma cena editável por decisão em `aidlc-docs/inception/application-design/diagrams/<nome>.excalidraw`. Use nomes descritivos, setas com sentido claro, rótulos legíveis e texto fora dos cruzamentos.
3. Use JSON Excalidraw v2. A cena ao lado, `example.excalidraw`, mostra a estrutura exportável. Use até 2.000 elementos, com identificadores únicos, e até 1 MiB por cena. Use formas, linhas, setas e texto, com `files: {}`. Preserve a fonte no projeto. A prévia em PNG é responsabilidade do aplicativo.
4. Em `application-design.md`, vincule cada diagrama ao requisito, escreva a decisão que a pessoa precisa revisar e registre casos de falha quando relevantes. Aponte as cenas em `visual-review.json` com caminhos relativos, por exemplo `diagrams/fluxo.excalidraw`.
5. Para uma mudança pontual, explique em `reason` por que a documentação escrita é suficiente e deixe `diagrams` vazio. Consulte a skill `html-wireframes` para preencher o mesmo manifesto, inclusive no trabalho de backend.

Marque o estágio como **Application Design** e o status como **Awaiting approval** em `aidlc-docs/aidlc-state.md`. Abra a revisão e aguarde a decisão humana. Se houver pedido de ajuste, revise os arquivos e mantenha o estágio pendente. Registre a aprovação e o marcador exato informado pelo harness em uma linha própria de `aidlc-docs/audit.md` somente quando a pessoa aprovar.
