# Security policy

RuDDI OS is a network appliance; security reports are welcome and handled
first.

**Report privately**: use the repository's private security advisory
feature, or email the maintainer listed on the repository page. Please do
not open a public issue for a vulnerability.

Include the build (`rpi1`, `rpi2`, `rpi3-5`), the version from
`/etc/os-release`, and how to reproduce it. You will get an answer within a
week.

What is in scope here (ruddi-os): the image, boot chain, partition layout,
update and signing path (RAUC, the tryboot backend, bundle hooks), system
configuration and packaged third-party components. Bugs in the RuDDI daemons
belong to ruddi-core, but reports sent here are forwarded.

Supported versions: the latest release on each update channel.
