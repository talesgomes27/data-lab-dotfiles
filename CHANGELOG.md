# Histórico de alterações

## Não publicado

- **Python antigo no sistema:** em releases com `/usr/bin/python3` anterior a
  3.11 (Ubuntu 22.04, RHEL 9), a CLI aceita `DEVSHELL_PYTHON` apontando para
  outro Python 3.11+, como o pacote `python3.11` da distribuição. O caminho é
  recusado se não for absoluto ou se outro usuário puder trocá-lo. O erro de
  versão antiga agora indica essa alternativa.

- **Desinstalar uv, Chezmoi, Nushell e Starship:** `uninstall --component`
  passa a aceitá-los, removendo só o executável que o recibo do install ou o
  pacote em cache provam ser da CLI. Um binário de outra fonte fica para
  remoção manual; `~/.local/bin` nunca é varrida. A saída (`leave`) continua
  sem removê-los e agora indica o comando.

- **Starship instalado pelo projeto:** deixa de vir do pacote da distribuição e
  passa a ser um componente de usuário como o uv, com a release oficial v1.27.0
  fixada por SHA-256 (musl estático, x86_64 e aarch64) em `~/.local/bin`. O
  setup o instala quando falta e o atualiza pelo recibo quando o manifesto muda.
  Um Starship já no PATH é mantido; `install --component starship` passa a usar
  o do projeto. O CI usa o mesmo install no lugar do download manual da 1.22.1.

- **Chezmoi deixa de ser necessário (ADR 005):** a CLI já calculava os bytes de
  cada dotfile; o Chezmoi só os renderizava de novo para conferir. Ele saiu do
  perfil `minimal` e do `check.sh`. A guarda de fontes estáticas continua.
  `install --component chezmoi` segue disponível, fora dos perfis. HOMEs
  aplicadas antes continuam funcionando sem `--profile`: o próximo `setup`
  só atualiza o arquivo de componentes. O `~/.local/bin/chezmoi` já instalado
  fica no lugar.
- **O `setup` oferece o comando `devshell`** em `~/.local/bin` como etapa
  opcional, com confirmação própria; recusar não cancela o setup.

- **`setup` atualiza ferramentas:** quando o manifesto traz versão nova de uv,
  Chezmoi, Nushell, plugins, fonte ou pyinit, o `install` troca os arquivos que
  o recibo do install anterior prova serem da CLI e intocados; o resto continua
  recusado. Sem backup: desfazer é reinstalar a versão anterior (D-043).
  uv, Chezmoi e Nushell passam a gravar recibo; instalações antigas precisam de
  um `install --component X` na versão atual para ganhá-lo.
- A ajuda lista `setup doctor diff plan apply ...`; `status` e `update`
  continuam aceitos como sinônimos de `plan` e `apply`.

- `pyinit` fixado no commit `aef9333` do python-template-linux (PRs #9 a #18
  do template). Projetos novos passam a ganhar `.github/workflows/ci.yml` e
  `.pre-commit-config.yaml`; há `--no-ide`, `--no-r`, `--no-git`, `--no-ci` e
  `--no-pre-commit` para não criar cada parte, `--dry-run` também na criação,
  `--version`, e `--list-backups`/`--restore ID` para os backups da migração.
  Para usar a versão nova, reinstale o componente:
  `./bin/devshell install --component pyinit`, revise o plano e aprove o hash.

- Instalação mais curta: o README e a instalação detalhada pedem um só
  `setup --profile ...` (o resumo inicial já inspeciona e o `doctor` roda no
  fim) e dizem que os perfis só precisam ser informados no primeiro `setup`.
- **Removido `bootstrap.sh`**: só repassava para `bin/devshell` e nenhum guia
  o usava. Use `./bin/devshell` (sem argumentos continua sendo `plan`).

- CI: `actions/checkout` fixado na v7.0.1 (Node.js 24), por SHA revisado na
  fonte oficial; some o aviso de Node.js 20 descontinuado.

- Para quem mantém o projeto: `scripts/review-manifests.py` propõe, como um
  patch revisável, as versões e os checksums novos dos manifestos. Ele confere
  cada artefato baixado e regenera os locks das ferramentas Python. O comando
  de geração do lock no CONTRIBUTING passa a usar `--no-build`.

- Comando novo `leave`, para a saída completa. Ele desinstala os componentes
  e desfaz a cadeia inteira de transações, com uma confirmação por etapa, e
  para antes de tocar em qualquer coisa se algum plano recusa. Com
  `--purge-state`, oferece no fim apagar o estado da CLI (palavra `apagar`).
- `rollback --all`: um só plano e um só hash para desfazer todas as
  transações, conferidas antes de qualquer gravação.

- Comando novo `uninstall --component python|devshell|pyinit|plugins|firacode`.
  Sem `--approve`, mostra o plano. Com `--approve`, remove só o que a CLI
  prova que instalou (bytes iguais ao gerado, ao manifesto, ao recibo, ao
  pacote em cache ou, nas venvs, ao lock); o resto fica como `manual`.
  Desfazer é reinstalar. O `uv`, o `chezmoi`, o `nu`, o CPython do uv e os
  pacotes do sistema nunca saem.
- O `install` de plugins, firacode e pyinit passa a gravar um recibo em
  `$XDG_STATE_HOME/devshell/install-receipts/`.

- **Mudança de comportamento do `apply`:** trocar de perfil passa a retirar os
  arquivos gerenciados que ficaram de fora. Só é removido o que está igual ao
  que a CLI escreveu, com backup e rollback; arquivo editado, ausente, inseguro
  ou que saiu do repositório só sai do registro. O `plan` mostra cada caso
  (`remove:`/`forget:`) e o `doctor` os acusa. No `setup`, remover pede a
  palavra `retirar`. Um `current.json` com formato inválido passa a ser
  recusado com saída 2.

- Comandos rodados com outra HOME ou outro `XDG_CONFIG_HOME` sobre o mesmo
  estado param com saída 2 antes de qualquer plano, mostrando a configuração
  que o estado registra; só `rollback --list` e `project` seguem. Era o
  caminho do incidente do R-046: com o `XDG_CONFIG_HOME` trocado, um `apply`
  sem mudanças gravava `minimal` no registro de perfis real.
- Mudar os perfis registrados sem arquivos a alterar agora cria uma transação,
  que aparece em `rollback --list` e pode ser desfeita. Antes, o registro era
  gravado sem rastro.

- Comandos sem `--profile` param com saída 2 quando os perfis lembrados
  tirariam componentes já aplicados em `~/.config/devshell/components`, e pedem
  `setup --profile ...` uma vez. Antes, um registro errado reduzia a HOME com
  um diff comum.

- O `next_step` do `doctor` deixa de sugerir `--profile` quando os perfis
  informados são os mesmos que estão lembrados.
- `rollback` de uma transação antiga, sem `previous_profiles`, não é mais
  recusado por um registro de perfis inseguro, que ele não altera.
- `apply` sem arquivos a alterar replaneja e confere a transação interrompida
  sob o lock antes de gravar os perfis.
- Se o ajuste de modos da venv recém-criada detectar um item trocado, a venv é
  removida, como nas demais falhas da instalação.

- CPython gerenciado com escrita de grupo/outros (ou outro caminho inseguro) em
  `UV_PYTHON_INSTALL_DIR` deixa de aparecer como "venv divergente, mova a venv":
  `doctor`, `install` e `setup` apontam o diretório do interpretador e o
  `chmod -R go-w` a aplicar nele, e o doctor mostra
  `interpretador uv com caminho inseguro` como ação manual.

- `apply` recusado por registro de perfis ou `current.json` inseguro (symlink,
  permissão aberta) não deixa mais um diretório de transação vazio, que depois
  bloqueava `rollback --prune` até ser removido à mão.

- O setup vira o caminho comum de atualização (`git pull` e `./bin/devshell
  setup`): começa por um resumo das etapas, só pergunta pelos componentes com
  algo a instalar e termina sem perguntas quando está tudo em dia. Oferece, com
  confirmação própria, tirar a escrita de grupo e outros das venvs das
  ferramentas.
- **Mudança de padrão:** os comandos sem `--profile` usam os perfis do último
  `apply` (gravados em `$XDG_STATE_HOME/devshell/profiles`, restaurados pelo
  `rollback`). Sem registro e com a HOME já aplicada além de `minimal`, eles
  param e pedem `setup --profile ...` uma vez. `project` e
  `install --component devshell` não leem o registro; `project` deixa de
  aceitar `--profile`, inclusive `--profile minimal`.
- O `doctor` termina com o próximo passo, e o JSON ganha o campo `next_step`
  (`kind`, `command`, `reason`, ou `null`).
  Um componente instalado em `~/.local/bin` fora do PATH da sessão aparece
  como "componente fora do PATH", com passo manual, e não como ausente. O
  plano do `rollback` mostra os perfis lembrados que voltam
  (`profiles_restore` no JSON).

- Ruff, pre-commit e IPython passam a ser instalados em venvs próprias, a partir
  de locks com hash de todas as dependências (`manifests/python-tools/`), com
  `uv pip install --require-hashes`. O `doctor` confere a venv contra o lock.
  **Migração:** quem já tem essas ferramentas pelo `uv tool` verá o `doctor` e o
  `setup` apontarem conflito até rodar `uv tool uninstall NOME` para cada uma e
  repetir `install --component python` aprovado. O uv mínimo com `science`
  passa a 0.13.5.

- O workflow `Verificações` passa a rodar toda segunda às 09:17 UTC com a
  cobertura do disparo manual: cenários opcionais sem skips, matriz de
  containers e smoke online.

- `rollback --list` mostra o histórico de transações com status, posição na
  cadeia e data de criação, que passa a ser gravada nas transações novas.
  `rollback --prune --keep N` remove backups antigos com plano, hash aprovado,
  lock e renomeação para `pruning/` antes da remoção; recusa transações
  interrompidas ou inválidas e avisa ao remover os backups anteriores ao
  primeiro `apply`. O rollback da transação mais antiga mantida deixa de
  apontar `latest` para uma transação podada.

- `scripts/check.sh` roda Ruff com regras de defeitos fixadas em `ruff.toml`
  (pyflakes, erros de sintaxe/importação, bugbear e `subprocess.run` sem
  `check`), sem regras de estilo. A versão exigida é a de `manifests/python.json`;
  `scripts/ci-setup.sh` instala essa mesma versão nos runners e containers.

- Segurança: a guarda de fontes estáticas do Chezmoi passa a ser uma lista
  permitida, recusando antes da renderização prefixos de atributo como
  `modify_` (script executado pelo Chezmoi), `create_`, `symlink_` e `exact_`.
  CLI, setup, instalação e helpers de Bash/Zsh/Nushell/direnv usam
  `/usr/bin/python3 -I`, sem carregar `.pth` de `.venv` ativa nem PYTHONPATH.

- Pin de `pyinit` atualizado para as correções A1–A6/A2-LF-01 e F1/P3:
  preservação de configurações, criação isolada, composição Ruff/pytest,
  seleção minor na migração, inferência do alvo Ruff e JupyterLab no grupo
  `notebook` do arquétipo `ds`. Gitlink, URL e checksum avançam juntos;
  a reinstalação do gerador continua explícita e separada dos dotfiles.

- `pyinit --migrate` para projetos legados: detecção conservadora, dry-run sem
  estado, backup/rollback e autorização direnv manual. O submódulo e o artefato
  são atualizados juntos por commit, URL e SHA-256; a instalação continua
  exigindo aprovação separada, sem alteração automática da HOME.

- Componente local `install --component devshell`: lançador em `~/.local/bin`
  para o checkout, com aprovação por hash, conflitos explícitos, backups
  privados e diagnóstico sem execução. Funciona offline e permite ao pyinit
  encontrar a CLI pelo PATH; a instalação continua separada dos dotfiles.

- Aliases eza `l`/`la` para grade, `ll`/`lla` para detalhes com Git e datas
  relativas e `lt`/`lta` para árvore de dois níveis, compartilhados por Bash/Zsh.
  Ícones sempre visíveis nesses seis atalhos; `l` substitui o atalho padrão do
  Ubuntu. O alias `ls` continua com ícones automáticos.

- Reparo de permissões lê somente a própria resposta, preservando confirmações
  posteriores quando chamado por pipe; EOF sem Enter cancela. Documentação do
  modo de manutenção
  `--fix-permissions [--sync] [--allow-direnv]` no template; submódulo e
  artefato `pyinit` atualizados juntos para o commit público revisado.

- Diagnóstico de `.venv` com caminhos e motivos exatos; comando `project doctor`
  e reparo explícito `project fix-permissions`, com confirmação/hash, registro
  dos modos anteriores e verificação de inodes. Sem chmod recursivo, criação
  de ambientes, sincronização ou autorização direnv automática.

- Extensão pessoal Zsh em `.zshenv.local`, com validação de caminhos, permissões
  e proprietário. O hash integral do bootstrap continua obrigatório; doctor
  não executa conteúdo pessoal. Recusa de `.zwc` que poderia substituir o texto
  conferido e exceção sticky limitada a diretórios do sistema.

- Template Python público fixado como submódulo. Perfil science instala seu
  gerador como `pyinit`, com aprovação própria, commit e SHA-256 verificados;
  `.envrc` criado com permissões privadas e autorização direnv manual.

- Ambiente pessoal Python opcional em `devshell/venvs/geral`, com seleção
  interativa em Bash/Zsh/Nushell e troca para `.venv` via `.envrc` autorizado.
  Preparação explícita, validação de caminhos e retorno ao ambiente anterior;
  sem downloads na navegação e sem remoção de ambientes no rollback.

- Matriz executa a suíte como usuário comum; Starship verificado também nas
  imagens. Disparo manual prepara dependências reais dos testes opcionais e
  recusa skips. Manual detalha os pré-requisitos por funcionalidade.

- Validação de argumentos com `if` explícito para compatibilidade com o ShellCheck
  do runner Ubuntu 24.04, preservando as recusas de entradas inválidas.

- Preparação da publicação: exclusão de caches/estado local, job CI `checks`
  com nome estável e política revisável de proteção da main para ativação no GitHub.

- Blocos Starship para Java, Rust e Go, com detecção nativa e versão disponível
  no ambiente; sem instalar os runtimes.

- Documentação reorganizada: README com navegação e glossário, instalação guiada,
  manual por tarefas, ciência de dados e diagnóstico do jlab. Planos e relatórios
  locais obsoletos removidos após consolidação das informações úteis.
- Nome Data Lab Dotfiles nos guias públicos; licença MIT destacada, com atribuição
  atual e histórica em LICENSE. Guia de contribuição e relato de vulnerabilidades.

- Perfil opt-in extras para btop, ncdu, tealdeer e Lazygit; DuckDB opcional
  inspecionado no perfil science. Prévia fzf, atalhos seguros e jlab interativo.
- Exemplos científicos isolados de pytest, JupyterLab, DuckDB/Polars/PyArrow
  e R/renv, com lock Python atualizado e sem instalação no sistema.
- Recusa de dois-pontos em diretórios inseridos no PATH para evitar divisão em
  entradas não verificadas.
- Rollback retomável e protegido contra alterações entre etapas; doctor informa
  configuração pendente e verifica arquivos essenciais e metadados uv.
- Artefatos recebem modo final antes da publicação; cache corrompido é
  identificado e preservado para inspeção.
- CI prepara Starship fixado e verificado para testar prompt com linguagens
  simuladas; atualização manual de Chezmoi tem procedimento e teste isolado.
- Zsh interativo usa zoxide no comando cd, mantendo z e zi disponíveis.
- Prompt Starship com blocos arredondados, cores, contexto Git, Python, R,
  Node.js, Quarto e Astro, duração e código de saída em duas linhas.
- FiraCode Nerd Font no perfil personal: ZIP oficial fixado e verificado,
  instalação de usuário e atualização Fontconfig, sem mudar o emulador.
- Inventário local distingue componentes reutilizados, gerenciados por uv e
  configurações aplicadas pelo projeto.


- Expressão do parser aceita igualmente por shfmt 3.12.0 e 3.14.1.

- Setup interativo por perfil, com revisão agregada de permissões, confirmação
  administrativa separada e hashes internos; os comandos individuais permanecem.

- CLI Bash com planejamento aprovado, diagnóstico, diff, dry-run e offline.
- Perfis combináveis e adaptadores de pacotes apenas para revisão manual.
- Dotfiles XDG de Zsh, Bash, Nushell, uv e Starship renderizados por Chezmoi.
- Instalação explícita de artefatos verificados e Python/ferramentas via uv.
- Backups, journal, recuperação de falhas e rollback restrito aos dotfiles.
- Testes isolados, CI proposta, documentação e exemplo científico com lock.

Compatibilidade e limitações são registradas em docs/VALIDATION.md; esta seção
não representa uma release publicada.
