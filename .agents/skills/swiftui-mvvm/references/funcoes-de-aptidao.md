# Funções de aptidão da arquitetura SwiftUI

Uma função de aptidão traduz uma propriedade arquitetural em uma verificação objetiva e repetível. Para cada proposta, fixe o comportamento que deve passar, um caso que deve falhar e a etapa do ciclo de desenvolvimento em que vale executá-la.

## Começar pelo fluxo de agentes

| Propriedade | Como verificar | Critério de aprovação |
| --- | --- | --- |
| A preferência do chat livre e o executor do projeto são independentes | UI com fixtures na entrada principal. Abra um projeto AI-DLC, selecione Codex como preferência e salve. Depois abra um chat livre e envie um turno. Verifique também o log de chamadas dos dois adaptadores. | A preferência salva aponta para Codex, o projeto continua com o runtime configurado e os rótulos, o modelo e o destino do envio correspondem à sessão de cada contexto. Se a ação disser **Começar conversa**, ela abre o chat correspondente. |
| Eventos antigos param na fronteira da sessão | Teste de reducer e efeito com cliente falso. Abra A, troque para B e entregue fora de ordem um estado pronto, um fragmento, um pedido de permissão e uma conclusão de A. Repita a abertura no mesmo projeto com uma nova tentativa. | Somente a sessão B altera transcript, permissões, status ou andamento. O efeito antigo recebe cancelamento e seus resultados tardios são descartados. |
| Decisões do AI-DLC exigem a ação correta | Fixture de execução com estado de espera. Reproduza resposta em fila ou transcrição, reabra o projeto e exercite o botão de aprovação separadamente. | Fila, transcrição e reabertura preservam o estado de espera. A aprovação ocorre uma vez pela confirmação explícita no contexto e na revisão corretos. |
| Histórico e rascunho pertencem ao contexto | Teste de integração com SQLite temporário. Grave rascunhos e mensagens em dois projetos e no chat livre, troque de contexto e relance. | Cada área recupera seus dados. O histórico de um projeto ou perfil permanece isolado da outra conversa, inclusive quando os agentes têm o mesmo nome. |

## Aplicar às fronteiras migradas

| Propriedade | Como verificar | Critério de aprovação |
| --- | --- | --- |
| Views recebem estado e enviam intenções | Inspecione a árvore sintática das declarações de views da feature migrada. Busque imports ou chamadas concretas de processo, SQLite, Keychain, rede e clientes ACP. Valide o verificador com pequenas fontes permitidas e proibidas. | A view renderiza dados e emite ações. Os adaptadores ficam nas fronteiras definidas. Um componente SwiftUI com estado visual local e um adaptador autorizado passam no teste. |
| O reducer é determinístico | Execute a mesma sequência de ações sobre estados iniciais equivalentes. Injete IDs e relógios nos testes dos efeitos. Onde existirem módulos separados, complemente com uma regra de dependências na direção do domínio. | Estado final e efeitos descritos são equivalentes. O reducer consegue rodar com valores e dependências controladas, sem processo, rede ou banco. |
| O alvo de implantação e o isolamento seguem suportados | Em CI, compile o scheme com o alvo macOS definido pelo projeto e modo de linguagem Swift 6. Use um ambiente macOS 13 para um smoke test quando precisar comprovar execução nessa versão. | O build passa com as verificações do compilador. Uso de API moderna em uma fronteira disponível funciona conforme o guard e o caminho compatível. Exceções a `@unchecked Sendable` ou `@preconcurrency` ficam em adaptadores com garantia de isolamento verificável. |
| Streaming mantém a interface responsiva | Rode um replay local de uma sequência fixa de fragmentos e mensagens. Meça hitches e invalidações no Instruments ou por signposts em um teste XCTest de desempenho. Use o mesmo hardware e fixture para estabelecer a linha de base e a tolerância. | O texto final permanece correto, a composição continua operável e as métricas ficam dentro do orçamento adotado. Eventos do transcript deixam controles sem dependência fora das atualizações desnecessárias. |

Ordem sugerida para o AI DLC. Primeiro automatize independência de agente e descarte de eventos antigos. Cubra decisões e histórico ao migrar as respectivas features. Aplique a análise estrutural ao código migrado e amplie sua cobertura conforme as fronteiras forem extraídas. Meça desempenho em um ambiente repetível antes de tornar o orçamento bloqueante.

Consulte as [referências de desenvolvimento](../../../../docs/referencias-externas.md#development-toolchain).
