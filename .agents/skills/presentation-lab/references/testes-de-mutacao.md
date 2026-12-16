# Verificar a sensibilidade da suíte

Use quando houver dúvida sobre um falso positivo, ao validar uma nova proteção ou ao rever um defeito que já escapou. Escolha uma falha plausível que preserve os demais sinais.

1. Execute o caso original e confira se passa pelo trecho alvo. Registre comando, perfil, revisão e resultado.
2. Em diretório temporário, copie as fontes e os recursos necessários da árvore atual, inclusive arquivos locais pertinentes. Use build e saída separados. Se precisar de um bundle para Acessibilidade, mantenha o alvo do Lab e os recursos da fixture. Nunca modifique referências aprovadas nem o checkout do usuário.
3. Mude somente o produtor do efeito. Preserve teste e expectativa. Confirme que o mutante foi realmente executado, por exemplo com um marcador local de teste. Execute o mesmo cenário.
4. Exija regressão pelo motivo esperado. Erro de compilação, permissão, timeout ou ausência de cenário deixam o experimento inconclusivo. Se o mutante executou e passou, registre a lacuna. Repita com o original e remova apenas os temporários criados.

| Controle | Mutação isolada | Evidência necessária |
| --- | --- | --- |
| `interaction question.multiple` | Em [ChatQuestionCard.swift](../../../../apps/macos/AIDLC/Conversations/Presentation/ChatQuestionCard.swift), imediatamente antes de `submit`, trocar somente `format` de “Relatório curto” para “Relatório completo” | A chave permanece igual e a asserção da resposta tipada falha. O PNG inicial pode ser idêntico. |
| `rendering markdown.code-long` | Remover a última quebra de linha apenas no valor copiado | A comparação dos bytes falha mesmo com geometria idêntica. |
| `visual markdown.code-long` | Alterar um espaçamento visível mantendo a cópia intacta | Diferença de dimensão ou pixels no perfil revisado. |
| `replay` | Em cópia isolada, permitir que o evento da tentativa anterior entre no transcript | A asserção falha no primeiro marco contaminado. |

Ao reforçar o teste, altere o oráculo de forma independente do código sob teste e repita o par original e mutante.
