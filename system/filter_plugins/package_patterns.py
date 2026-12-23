"""Ansible filter for package-name exclusion patterns."""

from fnmatch import fnmatchcase

from ansible.errors import AnsibleFilterError


def exclude_package_patterns(packages, patterns):
    if not isinstance(patterns, (list, tuple)) or not all(
        isinstance(pattern, str) for pattern in patterns
    ):
        raise AnsibleFilterError("dnf.restore_exclude_packages must be a list of strings")
    return [
        package
        for package in packages
        if not any(fnmatchcase(package, pattern) for pattern in patterns)
    ]


class FilterModule:
    def filters(self):
        return {"exclude_package_patterns": exclude_package_patterns}
