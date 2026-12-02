"""Disk handling of the Samurai OS installers (ADR-0012).

``request``    what a profile asks for (static checks, shared with the validator)
``inventory``  what the machine has (lsblk), and its fingerprint
``plan``       intent + inventory -> explicit operations, or the reasons to refuse
``checks``     root-only checks that look inside file systems, all before the first write
``execute``    the only code that changes a disk
"""
