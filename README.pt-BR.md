# Linux Server Performance Stats

[English](README.md) | **Português (Brasil)**

O `server-stats.sh` é um script Bash de arquivo único que mostra no terminal as estatísticas básicas de desempenho de um servidor Linux.

## Visão geral do projeto

O script responde às primeiras perguntas da verificação de um servidor: quanto da CPU está em uso, quanto resta de memória e de disco e quais processos consomem mais recursos. Ele usa ferramentas que já vêm na maioria das distribuições Linux, não precisa de root e não instala nada.

Página do projeto: https://roadmap.sh/projects/server-stats, uma proposta de projeto do roadmap.sh.

## Funcionalidades

- Uso total da CPU, somando todos os núcleos, medido em um intervalo configurável.
- Uso de memória baseado na memória *disponível*, para que o cache não seja confundido com memória ocupada.
- Uso de disco do sistema de arquivos raiz ou de qualquer caminho que você escolher.
- Os 5 processos que mais usam CPU e os 5 que mais usam memória.
- Hostname, sistema operacional, versão do kernel e tempo de atividade.
- Percentuais coloridos por gravidade: verde abaixo de 70%, amarelo a partir de 70% e vermelho a partir de 90%. As cores são desativadas quando a saída não é um terminal ou quando `NO_COLOR` está definida.
- Métricas que não podem ser lidas aparecem como `N/A`, e o restante do relatório é gerado normalmente.

## Requisitos

- Linux com `/proc` montado.
- Bash 4.0 ou superior. A versão mais antiga testada é a 5.1.
- `awk`, `df`, `ps` (do pacote procps ou procps-ng) e `sleep`.

Servidores normalmente já têm todos eles. Imagens mínimas de contêiner costumam vir sem o `ps`:

| Distribuição | Comando |
| --- | --- |
| Debian, Ubuntu | `sudo apt install procps` |
| Fedora, CentOS Stream, Rocky Linux, AlmaLinux | `sudo dnf install procps-ng` |
| Arch Linux | `sudo pacman -S procps-ng` |

O script verifica as dependências ao iniciar e lista as que estiverem faltando.

## Distribuições Linux suportadas

A suíte completa de testes foi executada nestes sistemas em 25 de dezembro de 2026:

| Distribuição | Ambiente | Bash | procps-ng | Resultado |
| --- | --- | --- | --- | --- |
| Ubuntu 24.04 | Máquina virtual | 5.2 | 4.0.4 | Passou |
| Ubuntu 22.04 | Contêiner | 5.1 | 3.3.17 | Passou |
| Debian 12 | Contêiner | 5.2 | 4.0.2 | Passou |
| Rocky Linux 9 | Contêiner | 5.1 | 3.3.17 | Passou |
| AlmaLinux 9 | Contêiner | 5.1 | 3.3.17 | Passou |
| Arch Linux | Contêiner | 5.3 | 4.0.8 | Passou |

Contêineres usam o kernel da máquina hospedeira. Por isso, essas execuções validam as ferramentas de cada distribuição, não o kernel dela.

Fedora e CentOS Stream oferecem as mesmas ferramentas e devem funcionar, mas a suíte completa ainda não foi executada neles. O Alpine Linux não é suportado por padrão, porque o `ps` do BusyBox não tem as opções necessárias.

## Instalação

```bash
git clone https://github.com/gustavo-h-probst/linux-server-performance-stats.git
cd linux-server-performance-stats
chmod +x server-stats.sh
```

## Uso

```bash
# Relatório completo com as opções padrão
./server-stats.sh

# Medir o uso da CPU durante 2 segundos
./server-stats.sh --interval 2

# Analisar o sistema de arquivos que contém /var
./server-stats.sh --disk /var

# Salvar um relatório sem códigos de cor
./server-stats.sh > report.log
```

## Opções de linha de comando

| Opção | Descrição | Padrão |
| --- | --- | --- |
| `--interval SECONDS` | Intervalo de coleta da CPU, de 0.1 a 3600 segundos | `1` |
| `--disk PATH` | Ponto de montagem, ou qualquer caminho dentro dele, a analisar | `/` |
| `--version` | Mostra a versão do script e encerra | |
| `-h`, `--help` | Mostra a ajuda e encerra | |

| Código de saída | Significado |
| --- | --- |
| `0` | Relatório gerado |
| `1` | Sistema não suportado ou dependência ausente |
| `2` | Argumento de linha de comando inválido |

## Exemplo de saída

Saída de `./server-stats.sh --interval 2` em um contêiner Debian 12 com alguns processos de demonstração. O script exibe o relatório em inglês:

```text
========================================================
             LINUX SERVER PERFORMANCE STATS
========================================================

SYSTEM INFORMATION
--------------------------------------------------------
Hostname:         demo-server
Operating System: Debian GNU/Linux 12 (bookworm)
Kernel:           6.18.44-fc-v5705
Uptime:           6 minutes

CPU USAGE
--------------------------------------------------------
Total CPU Usage:  6.3%

MEMORY USAGE
--------------------------------------------------------
Total:            15.7 GiB
Used:             675.8 MiB
Available:        15.1 GiB
Free:             14.9 GiB
Usage:            4.2%

DISK USAGE
--------------------------------------------------------
Filesystem:       /
Total:            252.0 GiB
Used:             12.2 GiB
Available:        56.7 GiB
Usage:            18%

TOP 5 PROCESSES BY CPU
--------------------------------------------------------
PID      USER             CPU%     COMMAND
8        root             25.7     perl
13       nobody           0.7      python3
7        root             0.7      python3
9        root             0.0      tail
10       root             0.0      sleep

TOP 5 PROCESSES BY MEMORY
--------------------------------------------------------
PID      USER             MEM%     COMMAND
8        root             0.8      perl
13       nobody           0.1      python3
7        root             0.1      python3
11       root             0.0      su
9        root             0.0      tail

========================================================
                     END OF REPORT
========================================================
```

## Implementação técnica

### CPU

A primeira linha de `/proc/stat` guarda o tempo que todos os núcleos, somados, passaram em cada estado desde o boot. Uma única leitura daria apenas a média desde o boot, então o script coleta duas amostras e as compara:

```text
idle  = idle + iowait
total = user + nice + system + idle + iowait + irq + softirq + steal
usage = 100 * (total_delta - idle_delta) / total_delta
```

O resultado fica sempre entre 0% e 100%, qualquer que seja o número de núcleos. `guest` e `guest_nice` ficam de fora porque o kernel já os inclui em `user` e `nice`.

### Memória

Os valores vêm de `/proc/meminfo`:

```text
used  = MemTotal - MemAvailable
usage = 100 * used / MemTotal
```

O Linux usa a memória ociosa como cache de disco e a libera quando necessário. `MemAvailable` leva isso em conta, e `MemFree` não. Em kernels anteriores ao 3.14, que não informam `MemAvailable`, o valor é estimado a partir da memória livre, dos buffers, do cache de páginas e do slab recuperável.

### Disco

Os valores vêm de `df -Pk`, cujo formato POSIX mantém cada sistema de arquivos em uma linha. O percentual é o informado pelo `df`: espaço usado dividido pela soma de usado e disponível, arredondado para cima. Essa soma pode ser menor que o total, porque alguns sistemas de arquivos reservam blocos para o root.

### Processos

As duas listas vêm do `ps`, ordenadas por `pcpu` ou `pmem`. O script exclui das listas a si mesmo e a seus comandos auxiliares.

O `ps` informa o uso de CPU de um processo como a média desde que ele iniciou, não durante o intervalo de coleta. O valor é relativo a um núcleo, então um processo com várias threads pode passar de 100%.

### Decisões de projeto

- `set -uo pipefail` é usado sem `-e`, para que uma métrica ilegível não interrompa o relatório. Os erros são tratados explicitamente.
- `LC_ALL=C` mantém o formato dos números e a saída dos comandos iguais em servidores de qualquer idioma.
- Os tamanhos usam unidades binárias (1 GiB = 1024 MiB), como `free -h` e `df -h`.
- `/etc/os-release` é lido como texto, sem `source`, para que seu conteúdo nunca seja executado.

### Limitações conhecidas

- Dentro de um contêiner, CPU, memória e tempo de atividade são os da máquina hospedeira, porque `/proc` não reflete os limites do contêiner.
- Um sistema de arquivos é analisado por execução.
- O `ps` mostra nomes de processos cortados em 15 caracteres, um limite do kernel. Nomes de usuário são cortados em 16 para manter as colunas alinhadas.

## Estrutura do projeto

```text
linux-server-performance-stats/
├── server-stats.sh             # O script
├── README.md                   # Documentação em inglês
├── README.pt-BR.md             # Documentação em português
├── LICENSE
├── .gitignore
└── tests/
    └── test-server-stats.sh    # Testes automatizados
```

## Testes

```bash
./tests/test-server-stats.sh
```

A suíte é escrita em Bash puro e não precisa de framework nem de root. Ela tem duas partes:

- **Testes unitários** substituem `/proc` por arquivos de exemplo e simulam `df`, `ps` e `sleep`, para conferir os cálculos com valores conhecidos.
- **Testes de ponta a ponta** executam o script real e verificam códigos de saída, argumentos, dependências ausentes, execução sem privilégios e a ordem das listas de processos.

Os dois scripts também passam no [ShellCheck](https://www.shellcheck.net/):

```bash
shellcheck -x -P SCRIPTDIR server-stats.sh tests/test-server-stats.sh
```

## Melhorias futuras

- Analisar vários discos em uma execução.
- Alertas configuráveis de uso de CPU, memória e disco.
- Saída em JSON.
- Histórico de métricas e execução agendada com cron.
- Estatísticas de rede.
- Monitoramento de processos específicos.
- Integração com ferramentas de monitoramento.

## Licença

Distribuído sob a licença MIT. Consulte o arquivo [LICENSE](LICENSE).
