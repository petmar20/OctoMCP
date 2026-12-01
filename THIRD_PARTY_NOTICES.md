# Third-party software

OctoMCP's own code is MIT licensed (see `LICENSE`). The release zip also carries these programs, unmodified.

## TightVNC Server

- Copyright GlavSoft LLC.
- License: GNU General Public License, version 2.
- Included as the official signed installer (`tightvnc/*.msi`), exactly as GlavSoft publishes it.
- Source code: https://www.tightvnc.com/download.php (the "Source code" section). You can also ask the OctoMCP maintainers for a copy of the source matching the bundled version, by opening an issue at https://github.com/petmar20/OctoMCP/issues, for three years after that release.

## Win32-OpenSSH

- Copyright Tatu Ylonen, the OpenBSD project, Microsoft Corporation and others.
- License: the OpenSSH license (BSD-style), in `openssh/LICENCE` in the release zip.
- Included as Microsoft's signed installer (`openssh/*.msi`), exactly as published.
- Source code: https://github.com/PowerShell/openssh-portable

## Node.js

- Copyright Node.js contributors.
- License: MIT and others, listed in `node/LICENSE` in the release zip.
- Source code: https://github.com/nodejs/node

## npm packages

The server's dependencies are in `server/node_modules`, each with its own license file. The direct ones are:

| Package | License |
| --- | --- |
| @modelcontextprotocol/sdk | MIT |
| des.js | MIT |
| pngjs | MIT |
| zod | MIT |
