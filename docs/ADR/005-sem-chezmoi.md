# ADR 005 — Aplicação sem executar o Chezmoi

Status: adotada em 2026-12-08; substitui a [ADR 002](002-chezmoi.md).

A ADR 002 restringiu as fontes a arquivos estáticos para manter o plano sem
escrita e sem rede. Com isso, os bytes de cada destino já eram o próprio
arquivo de `dotfiles/`, calculado em Python; o Chezmoi só renderizava numa HOME
temporária para confirmar o mesmo resultado. Essa conferência não podia
divergir, mas exigia baixar, instalar e manter fixada mais uma ferramenta no
perfil `minimal`.

Decisão (D-044): a CLI deixa de executar o Chezmoi e ele sai do `minimal`.
A guarda de fontes estáticas continua e roda antes de cada `apply`; o journal,
o hash e o rollback não mudam. `dotfiles/` mantém o layout do Chezmoi, e
`install --component chezmoi` continua disponível para quem quiser a
ferramenta, fora dos perfis. Um componente que saiu de todos os perfis não
conta como redução de perfil na guarda R-046, para que HOMEs aplicadas antes
desta decisão não fiquem travadas.

Consequência: adotar templates ou scripts no futuro exige um renderizador e
uma nova revisão do contrato de planejamento seguro.
