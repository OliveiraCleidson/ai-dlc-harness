# Evidências e aceite

Para `test`, `capture` e `diff`, localize `.build/presentation/<runID>/result.json`. Guarde o comando de reprodução, os IDs dos casos executados e o primeiro diagnóstico. Confira `revision` e `dirtyTree`. Se houver mudanças locais, o SHA sozinho não reproduz a árvore testada. Exclua dados reais das evidências.

| Código da CLI | Interpretação |
| --- | --- |
| 0 | Conferir casos e, quando aplicável, capturas e efeitos. Um filtro que não exercitou a hipótese deixa a hipótese aberta. |
| 1 | Regressão. Identificar primeiro marco e esperado versus observado. Em mutação deliberada, confirmar que a falha corresponde ao defeito introduzido. |
| 2 | Entrada ou seleção inválida. Conferir catálogo e filtros. |
| 3 | Infraestrutura indisponível ou perfil incompatível. Conferir diagnóstico. |
| 4 | Tempo esgotado. Preservar o último marco antes de investigar estabilidade ou sessão. |

Não descarte uma primeira falha porque a repetição passou. Ao destacar uma correção, compare o mesmo caso e informe o que foi observado em cada fronteira.

**Exemplo de conclusão.** “O cartão bloqueou revisão sem a observação obrigatória. Ao preencher os campos, o Lab registrou uma resposta igual ao JSON esperado. O App Server simulado recebeu um RPC. Falta confirmar o fluxo com provedor autenticado.”

Adapte o relato à evidência efetivamente coletada. Para aceite real, informe provedor, versão, modo e emissão observada da solicitação. Um turno sem solicitação fica inconclusivo. Para limitações de persistência, diga se a verificação reutilizou o ViewModel ou abriu uma nova instância.
