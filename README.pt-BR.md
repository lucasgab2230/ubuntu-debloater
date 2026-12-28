# Ubuntu Debloater

**Remova bloatware do Ubuntu e dos seus sabores — com segurança, vendo a simulação completa antes de qualquer remoção.**

[🇺🇸 Read in English](README.md)

[![Licença: MIT](https://img.shields.io/github/license/lucasgab2230/ubuntu-debloater)](LICENSE)
[![Estrelas](https://img.shields.io/github/stars/lucasgab2230/ubuntu-debloater)](https://github.com/lucasgab2230/ubuntu-debloater/stargazers)
[![Forks](https://img.shields.io/github/forks/lucasgab2230/ubuntu-debloater)](https://github.com/lucasgab2230/ubuntu-debloater/network/members)
[![Último commit](https://img.shields.io/github/last-commit/lucasgab2230/ubuntu-debloater)](https://github.com/lucasgab2230/ubuntu-debloater/commits/main)
[![Linguagem principal](https://img.shields.io/github/languages/top/lucasgab2230/ubuntu-debloater)](https://github.com/lucasgab2230/ubuntu-debloater)

Ubuntu, Kubuntu, Xubuntu, Lubuntu e Linux Mint vêm com jogos, suítes de
escritório, apps de mídia e pacotes de telemetria que muita gente nunca
abre. O Ubuntu Debloater remove os que você não quer — mas, diferente de
uma lista de `apt purge` copiada de um blog, ele **simula a remoção
antes** e mostra tudo que o `apt` levaria junto (dependências e
metapacotes do desktop inclusos) antes de você confirmar. E registra
exatamente o que foi removido, para você poder desfazer.

## Recursos

- **Detecção de sabor que funciona de verdade** — Kubuntu, Xubuntu e
  Lubuntu reportam `ID=ubuntu` no `/etc/os-release`, então o script
  detecta o sabor pelo metapacote do desktop instalado e escolhe a lista
  certa.
- **Simulação antes de remover** — roda `apt-get -s purge` e mostra o
  conjunto completo da remoção, com aviso destacado se um metapacote do
  desktop (ex.: `ubuntu-desktop`) sairia junto.
- **Categorias e perfis** — os pacotes são agrupados em `games`,
  `office`, `media`, `communication`, `telemetry` e `system`. Remova só
  o que quiser com `--category games,media`, ou use `--profile light`
  para apenas as categorias mais seguras (jogos, telemetria e mídia).
- **`--dry-run` e `--list`** — veja tudo antes, ou liste categorias e
  pacotes com marcações de instalado / não instalado / protegido, sem
  remover nada.
- **Pacotes protegidos** — ferramentas de acessibilidade,
  `apt`/`dpkg`/`systemd`, metapacotes do desktop e outros essenciais
  nunca são alvo, mesmo se alguém os adicionar a uma lista.
- **Registro e reversão** — exatamente o que foi removido é gravado em
  `/var/lib/ubuntu-debloater/last-removed.txt`;
  `scripts/revert_debloat.sh` reinstala precisamente isso, e se recusa a
  adivinhar quando não há registro.
- **Limpeza segura** — o `autoremove` também é simulado, listado e
  confirmado à parte. Nunca às cegas.
- **Módulo Snap opcional** — o Snap nunca é tocado por padrão. Só com a
  flag explícita `--snap` ele oferece remover snaps de bloatware (App
  Center/Snap Store, Firefox, Thunderbird, ...), com aviso e confirmação
  próprios; remover o suporte a Snap por completo exige uma segunda
  flag, `--remove-snapd`.
- **Telemetria em categoria própria** — `popularity-contest` e companhia
  ficam agrupados à parte; os daemons de relatório de falhas
  (`whoopsie`, `apport`, `ubuntu-report`) continuam protegidos, a menos
  que você passe explicitamente `--include-telemetry-daemons`.
- **Listas simples e editáveis** — um pacote por linha em
  `config/*.list`, com comentários explicando por que cada pacote está
  ali.

## Distribuições suportadas

| Distribuição | Lista de pacotes |
| --- | --- |
| Ubuntu (GNOME) | `config/ubuntu_bloat.list` |
| Kubuntu | `config/kubuntu_bloat.list` |
| Xubuntu | `config/xubuntu_bloat.list` |
| Lubuntu | `config/lubuntu_bloat.list` |
| Linux Mint | `config/mint_bloat.list` |

A lista `config/common_bloat.list` é somada à lista de cada sabor (as
duplicatas são removidas automaticamente).

## Instalação

### Opção 1: instalar como comando

```bash
git clone https://github.com/lucasgab2230/ubuntu-debloater.git
cd ubuntu-debloater
sudo ./install.sh
```

Isso instala em `/opt/ubuntu-debloater` e cria o comando
`ubuntu-debloater`:

```bash
ubuntu-debloater --dry-run   # prévia, não remove nada
sudo ubuntu-debloater        # execução interativa
```

Para desinstalar: `sudo /opt/ubuntu-debloater/uninstall.sh`.

### Opção 2: rodar direto do clone

```bash
git clone https://github.com/lucasgab2230/ubuntu-debloater.git
cd ubuntu-debloater
chmod +x debloat.sh
./debloat.sh --dry-run   # veja a prévia primeiro!
sudo ./debloat.sh
```

## Uso

Sem opções, a execução é interativa: detecta a distribuição, mostra um
resumo por categoria, simula a remoção, pede confirmação, remove,
registra o que foi removido e oferece a limpeza com `autoremove`
confirmada à parte.

```bash
sudo ./debloat.sh                          # execução interativa
./debloat.sh --dry-run                     # só prévia, não remove nada
./debloat.sh --list                        # categorias/pacotes da sua distro
./debloat.sh --list --distro kubuntu       # prévia da lista de outro sabor
sudo ./debloat.sh --category games         # remover só os jogos
sudo ./debloat.sh --category games,media   # jogos e mídia
sudo ./debloat.sh --profile light          # só jogos, telemetria e mídia
sudo ./debloat.sh --snap                   # também oferecer remover snaps
sudo ./debloat.sh --snap --remove-snapd    # ...e o suporte a Snap inteiro
./debloat.sh --help                        # todas as opções, documentadas
```

> **Sobre o `--snap`:** no Ubuntu 24.04+, Firefox e Thunderbird são
> pacotes Snap, e a App Center também. Remover esses snaps significa
> perder esses apps (e, com `--remove-snapd`, o suporte a Snap e o
> Livepatch por completo). Por isso o Snap é só com flag explícita, com
> aviso e confirmação próprios. Leia o aviso antes de confirmar.

### Como é a saída

Saída real de `--list --distro ubuntu` (trecho):

```text
$ ./debloat.sh --list --distro ubuntu
[INFO] Starting Ubuntu Debloater 2.0.0...
[INFO] Using forced distribution list: Ubuntu (--distro ubuntu)

----------------------------------------------------
Packages by category for Ubuntu (profile: full):
----------------------------------------------------

[games]
  - gnome-mahjongg [not installed]
  - gnome-mines [not installed]
  - gnome-sudoku [not installed]
  - aisleriot [not installed]
  - quadrapassel [not installed]
  - hitori [not installed]
  - lightsoff [not installed]
  - swell-foop [not installed]
[office]
  - libreoffice-common [installed]
  - libreoffice-calc [not installed]
  - libreoffice-draw [not installed]
  - libreoffice-impress [not installed]
  - libreoffice-math [not installed]
  - libreoffice-writer [not installed]
[media]
  - rhythmbox [not installed]
  - cheese [not installed]
  ...
[telemetry]
  - popularity-contest [not installed]
  - whoopsie [protected]
  - apport [protected]
  - apport-gtk [protected]
  - ubuntu-report [protected]
```

## Segurança

Remover pacotes do sistema sempre tem algum risco, então a ferramenta é
feita para mostrar exatamente o que vai acontecer antes:

- **Comece sempre pelo `--dry-run`.** Ele mostra os candidatos e a
  simulação completa do `apt` sem remover nada.
- **Revise a simulação.** Se um metapacote do desktop seria removido, o
  script destaca isso. É o seu sinal para parar e pensar.
- **Faça backup antes.** Um backup do sistema ou snapshot de VM antes de
  debloatear é fortemente recomendado.
- **"Bloatware" é subjetivo.** As listas refletem escolhas comuns; se
  você usa LibreOffice ou Thunderbird todo dia, não remova as categorias
  `office` ou `communication`. Edite as listas para o seu sistema.
- **`--yes` pula todas as confirmações.** A simulação continua sendo
  mostrada, mas não há última chance de cancelar. Revise com
  `--dry-run` antes, principalmente em scripts.

## Como reverter

Tudo que foi removido fica registrado em
`/var/lib/ubuntu-debloater/last-removed.txt` (snaps inclusos, marcados
como snaps). Para reinstalar exatamente o que foi registrado:

```bash
sudo ./scripts/revert_debloat.sh
```

Se não houver registro, o script de reversão explica isso e não instala
nada — ele nunca adivinha.

## Personalizando as listas de pacotes

Cada lista em `config/` tem um pacote por linha, agrupado por marcadores
de categoria:

```text
# category: games
gnome-mahjongg
gnome-mines # comentários na mesma linha são aceitos
# aisleriot   <- comentado = mantido
```

Comente (ou apague) qualquer pacote que você queira manter, ou adicione
os seus sob o marcador `# category:` certo (`games`, `office`, `media`,
`communication`, `telemetry`, `system`). Veja
[docs/package_lists_guide.md](docs/package_lists_guide.md) para detalhes,
[docs/usage.md](docs/usage.md) para o guia completo de uso e
[docs/troubleshooting.md](docs/troubleshooting.md) se algo der errado.

## Testes

A suíte de testes usa mocks de `sudo`/`apt-get`/`dpkg-query`/`snap`,
então não toca em nada do seu sistema:

```bash
bash tests/test_debloat.sh
shellcheck -x --source-path=SCRIPTDIR debloat.sh install.sh uninstall.sh scripts/*.sh tests/*.sh
```

## Como contribuir

Issues e pull requests são bem-vindos **neste** repositório:
<https://github.com/lucasgab2230/ubuntu-debloater>. Sugestões de
pacotes, listas de novos sabores e relatos de bug ajudam muito — veja o
[CONTRIBUTING.md](CONTRIBUTING.md) para começar.

Se o Ubuntu Debloater limpou o seu sistema, considere deixar uma ⭐ —
ajuda outras pessoas a encontrá-lo.

## Licença

[MIT](LICENSE) © Lucas Witchemichen
