---
name: swiftui-mvvm
description: Projeta, implementa e revisa interfaces nativas macOS em Swift e SwiftUI neste repositório. Use para layout, janelas, navegação, comandos, atalhos, foco, acessibilidade, feedback e componentes, além de estado, MVVM com fluxo unidirecional, concorrência Swift 6 e integração com o helper Go.
---

# Desenvolver SwiftUI com MVVM no AI DLC

Antes de editar, leia as instruções do repositório e o alvo de implantação do Xcode. Identifique a origem do dado, quem pode alterá-lo e quanto tempo deve sobreviver. Para mudanças em uma feature existente, siga a entrada real da aplicação e preserve os contratos que ela usa.

## Interface nativa macOS

Ao projetar ou revisar uma tela, identifique a tarefa principal, quais informações precisam ficar visíveis juntas e como a pessoa conclui o fluxo pelo teclado. Escolha os controles nativos que atendem à tarefa e confirme o comportamento na menor janela utilizável. Consulte [UI nativa macOS](references/ui-nativa-macos.md) para decidir entre janelas, painéis e controles, conferir a disponibilidade das APIs e selecionar as verificações de interação relevantes.

## Estado e responsabilidades

- **View** recebe valores para exibir e emite intenções. Uma view reutilizável pode ter `@State private` para expansão, foco, seleção temporária ou animação que vivem com sua identidade. Se o dado precisa sobreviver à troca de tela, ser compartilhado, orientar navegação ou disparar regras de negócio, atribua sua propriedade à feature ou à cena.
- **ViewModel** projeta o estado em dados de apresentação e traduz intenções em ações. Derive rótulos, disponibilidade de botões e estados vazios da mesma fonte. Exponha escrita por ação ou método. Use `Binding` para edição de um dado cujo dono já está definido. Se a escrita tem uma regra, encaminhe o setter por uma ação.
- **Store e reducer** concentram transições compartilhadas ou ligadas a efeitos. Prefira `struct` para snapshots e `enum` com valores associados para estados mutuamente exclusivos. Uma ação altera o estado pelo reducer síncrono, ou devolve a descrição de um efeito. A conclusão do efeito volta como ação. Use um ViewModel pequeno para interações simples e introduza um reducer quando as transições precisarem ser coordenadas ou testadas em conjunto.
- **Serviços e repositórios** executam I/O e convertem dados externos em eventos tipados. Injete dependências na fronteira da feature ou da cena. Mantenha ACP e o helper Go no adaptador da sessão. Leia o andamento canônico do AI-DLC pelo helper. Use o SQLite existente para histórico e rascunhos e preferências para escolhas persistidas.

No AI DLC, a preferência da pessoa fornece o agente padrão do projeto e das novas conversas livres. Uma aba adicional pode escolher outro agente e ler o mesmo estado do projeto. Derive ícone, nome, modelo e estado do chat de uma projeção coerente da conexão. Durante a abertura, apresente o destino como solicitação pendente. Vincule eventos assíncronos a uma identidade de contexto e de tentativa de conexão. Ao trocar de projeto, agente ou sessão, descarte eventos da tentativa anterior mesmo quando o cancelamento chegar tarde.

## Escolhas idiomáticas no SwiftUI

- Mantenha o caminho compatível com macOS 13 com `ObservableObject` e `@Published`, `@StateObject` no dono e `@ObservedObject` nas views que recebem a instância. Para código com disponibilidade macOS 14 ou posterior, prefira `@Observable`, `@State` no dono e `@Bindable` onde uma view precisa projetar bindings. Use `@Environment` para dependências que pertencem à cena ou a uma subárvore identificável. [Observação em alvos anteriores ao macOS 14](https://developer.apple.com/documentation/swiftui/monitoring-model-data-changes-in-your-app) · [Migração para Observation](https://developer.apple.com/documentation/swiftui/migrating-from-the-observable-object-protocol-to-the-observable-macro)
- Dê identidade estável a linhas, conversas e previews. Passe à view a projeção que ela lê, especialmente em listas e streaming. Mantenha `body` leve e use `.task(id:)` para tarefas que pertencem à view e dependem de uma chave. Guarde o ciclo de vida de sessões que sobrevivem à view no serviço ou no store. [Identidade e ciclo de vida no SwiftUI](https://developer.apple.com/videos/play/wwdc2021/10022/) · [Tarefas dependentes de identidade](https://developer.apple.com/documentation/swiftui/view/task%28id%3Aname%3Apriority%3Afile%3Aline%3A_%3A%29)
- Proteja estado de UI com `@MainActor`. Use concorrência estruturada, passe valores `Sendable` pelas fronteiras de isolamento e injete um relógio quando o teste depender de tempo. Execute trabalho bloqueante em uma fronteira adequada ao tipo de I/O. Verifique o contexto após `await` antes de publicar resultados. [Isolamento e data-race safety no Swift 6](https://www.swift.org/migration/documentation/swift-6-concurrency-migration-guide/dataracesafety/)

Para escolher APIs, bibliotecas ou ler exemplos compiláveis de componente e sessão, consulte [SwiftUI e exemplos](references/swiftui-e-exemplos.md).

## Verificação

Converta a regra alterada em uma asserção observável. Para Swift, compile o scheme `AIDLC` com o alvo de implantação do projeto. Para mudanças em navegação, sessão ou chat, use a fixture relevante em `apps/macos/tests/verify-onboarding.sh` e cubra a rota principal quando ela fizer parte do comportamento. Para mudanças no contrato com o Go, verifique também os testes do helper. Em uma migração, aplique as regras de arquitetura primeiro ao fluxo alterado e registre a dívida preexistente com base no código.

Em revisões de arquitetura ou trabalho de CI, consulte as [funções de aptidão propostas](references/funcoes-de-aptidao.md). Escolha as verificações ligadas ao fluxo modificado e informe quais foram executadas e o que elas demonstraram.
