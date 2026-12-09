[![add-on registry](https://img.shields.io/badge/DDEV-Add--on_Registry-blue)](https://addons.ddev.com)
[![tests](https://github.com/perimetre/ddev-perimetre/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/perimetre/ddev-perimetre/actions/workflows/tests.yml?query=branch%3Amain)
[![last commit](https://img.shields.io/github/last-commit/perimetre/ddev-perimetre)](https://github.com/perimetre/ddev-perimetre/commits)
[![release](https://img.shields.io/github/v/release/perimetre/ddev-perimetre)](https://github.com/perimetre/ddev-perimetre/releases/latest)

# DDEV Perimetre

## Overview

This add-on integrates Perimetre into your [DDEV](https://ddev.com/) project.

## Installation

```bash
ddev add-on get perimetre/ddev-perimetre
ddev restart
```

After installation, make sure to commit the `.ddev` directory to version control.

## Usage

| Command | Description |
| ------- | ----------- |
| `ddev describe` | View service status and used ports for Perimetre |
| `ddev logs -s perimetre` | Check Perimetre logs |
| `ddev ssh -s perimetre` | Open a shell in the Perimetre container |

## Advanced Customization

To change the Docker image:

```bash
ddev dotenv set .ddev/.env.perimetre --perimetre-docker-image="ddev/ddev-utilities:latest"
ddev add-on get perimetre/ddev-perimetre
ddev restart
```

Make sure to commit the `.ddev/.env.perimetre` file to version control.

All customization options (use with caution):

| Variable | Flag | Default |
| -------- | ---- | ------- |
| `PERIMETRE_DOCKER_IMAGE` | `--perimetre-docker-image` | `ddev/ddev-utilities:latest` |

## Credits

**Contributed and maintained by [@perimetre](https://github.com/perimetre)**
