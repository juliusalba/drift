#!/usr/bin/env python3
"""Drift Screen Discovery — Static analysis of SwiftUI View graph."""

import os
import re
import json
import sys
from pathlib import Path
from dataclasses import dataclass, asdict, field
from typing import Optional


@dataclass
class Screen:
    name: str
    file_path: str
    view_type: str  # root, tab, sheet, navigation, fullscreen
    navigation_parent: Optional[str] = None
    has_preview: bool = False
    confidence: float = 0.0
    reasons: list[str] = field(default_factory=list)


EXCLUDE_DIRS = {
    '.build', 'DerivedData', 'Pods', '.swiftpm', 'Build', '.git',
    'Tests', 'UITests', 'node_modules',
}

LOW_SIGNAL_PATH_PARTS = {
    'Core', 'Components', 'DesignSystem', 'Theme', 'Themes', 'UI',
    'Assets.xcassets', 'Preview Content', 'Examples', 'Samples',
}

NON_APP_SURFACE_PARTS = {
    'Watch App', 'WatchKit', 'Widgets', 'Widget', 'AppIcon.appiconset',
}

COMPONENT_SUFFIXES = (
    'Row', 'Cell', 'Card', 'Tile', 'Item', 'Button', 'Icon', 'Badge', 'Chip',
    'Pill', 'Label', 'Header', 'Footer', 'Background', 'Overlay', 'Shape',
    'Style', 'Modifier', 'Menu', 'Bar', 'Ring', 'Mark', 'Logo', 'Section',
    'Metric', 'Stat', 'Indicator', 'Divider', 'Gradient', 'Container',
)

SCREEN_NAME_HINTS = (
    'View', 'Screen', 'Page', 'Dashboard', 'Tab', 'Sheet', 'Flow', 'Onboarding',
    'Login', 'SignIn', 'Signup', 'Settings', 'Profile', 'Home', 'Detail',
    'Editor', 'Builder', 'Library', 'Search', 'Checkout', 'Paywall', 'Coach',
    'Chat', 'Health', 'Workout', 'Nutrition', 'Recover', 'Trends', 'Today',
)


def find_swift_files(project_dir: str) -> list[Path]:
    """Find all .swift files, excluding build/derived data dirs."""
    results = []
    for root, dirs, files in os.walk(project_dir):
        dirs[:] = [d for d in dirs if d not in EXCLUDE_DIRS and not d.endswith('.xcodeproj')]
        for f in files:
            if f.endswith('.swift'):
                results.append(Path(root) / f)
    return results


def extract_views(file_path: Path) -> list[dict]:
    """Extract View structs from a Swift file."""
    content = file_path.read_text(errors='replace')
    views = []

    view_pattern = re.compile(
        r'struct\s+(\w+)\s*(?:<[^>]*>)?\s*:\s*[^{]*\bView\b[^{]*\{',
        re.MULTILINE
    )

    for match in view_pattern.finditer(content):
        name = match.group(1)
        if name.endswith('_Previews') or name == 'Previews':
            continue

        has_preview = bool(re.search(r'#Preview|PreviewProvider', content))

        views.append({
            'name': name,
            'file_path': str(file_path),
            'has_preview': has_preview,
        })

    return views


def detect_navigation(file_path: Path, view_name: str) -> list[dict]:
    """Detect navigation targets from a view."""
    content = file_path.read_text(errors='replace')
    targets = []

    nav_pattern = re.compile(r'NavigationLink\s*\([^)]*destination\s*:\s*(\w+)\s*\(')
    for m in nav_pattern.finditer(content):
        targets.append({'target': m.group(1), 'type': 'navigation', 'parent': view_name})

    nav_pattern2 = re.compile(r'NavigationLink\s*\{[^}]*?(\w+View)\(\)')
    for m in nav_pattern2.finditer(content):
        targets.append({'target': m.group(1), 'type': 'navigation', 'parent': view_name})

    sheet_pattern = re.compile(r'\.sheet\s*\([^)]*\)\s*\{[^}]*?(\w+View)\s*\(')
    for m in sheet_pattern.finditer(content):
        targets.append({'target': m.group(1), 'type': 'sheet', 'parent': view_name})

    cover_pattern = re.compile(r'\.fullScreenCover\s*\([^)]*\)\s*\{[^}]*?(\w+View)\s*\(')
    for m in cover_pattern.finditer(content):
        targets.append({'target': m.group(1), 'type': 'fullscreen', 'parent': view_name})

    tab_pattern = re.compile(r'TabView[^{]*\{([\s\S]*?)\n\s*\}')
    for m in tab_pattern.finditer(content):
        tab_body = m.group(1)
        tab_views = re.findall(r'(\w+View)\s*\(\)', tab_body)
        for tv in tab_views:
            targets.append({'target': tv, 'type': 'tab', 'parent': view_name})

    tagged_tab_pattern = re.compile(r'(\w+View)\s*\([\s\S]{0,600}\)\s*[\s\S]{0,240}?\.tag\s*\(')
    for m in tagged_tab_pattern.finditer(content):
        targets.append({'target': m.group(1), 'type': 'tab', 'parent': view_name})

    stack_tab_pattern = re.compile(r'NavigationStack\s*\{([\s\S]*?)\n\s*\}\s*\n\s*\.tag\s*\(')
    for m in stack_tab_pattern.finditer(content):
        stack_body = m.group(1)
        view_match = re.search(r'(\w+View)\s*\(', stack_body)
        if view_match:
            targets.append({'target': view_match.group(1), 'type': 'tab', 'parent': view_name})

    return targets


def path_parts(file_path: str) -> set[str]:
    return set(Path(file_path).parts)


def is_non_app_surface(file_path: str) -> bool:
    text = file_path.lower()
    parts = path_parts(file_path)
    if any(part in parts for part in NON_APP_SURFACE_PARTS):
        return True
    return any(token in text for token in ('watch app', 'watchkit', 'widget', 'widgets'))


def score_view(name: str, file_path: str, view_type: str, parent: Optional[str], has_preview: bool) -> tuple[float, list[str]]:
    score = 0.0
    reasons: list[str] = []
    parts = path_parts(file_path)

    if is_non_app_surface(file_path):
        return 0.0, ['non-app surface']

    if view_type in {'tab', 'sheet', 'fullscreen'}:
        score += 0.55
        reasons.append(view_type)
    elif view_type == 'navigation':
        score += 0.40
        reasons.append('navigation target')
    elif name in {'ContentView', 'RootView'}:
        score += 0.55
        reasons.append('app root')

    if any(part == 'Features' for part in parts):
        score += 0.25
        reasons.append('feature path')

    if any(hint in name for hint in SCREEN_NAME_HINTS):
        score += 0.18
        reasons.append('screen-like name')

    if name.endswith(('DashboardView', 'TabView', 'Screen', 'Page', 'Sheet', 'Flow')):
        score += 0.20
        reasons.append('screen suffix')

    if has_preview:
        score += 0.05
        reasons.append('preview')

    if any(part in LOW_SIGNAL_PATH_PARTS for part in parts):
        score -= 0.25
        reasons.append('shared-ui path')

    if re.search(r"(example|sample|demo|usage)", file_path, re.I):
        score -= 0.35
        reasons.append('example path')

    if name.endswith(COMPONENT_SUFFIXES):
        score -= 0.35
        reasons.append('component suffix')

    if parent and parent == name:
        score -= 0.10

    return max(0.0, min(1.0, score)), reasons


def discover_screens(project_dir: str, include_all: bool = False, threshold: float = 0.55) -> dict:
    """Main discovery function. Returns structured screen data."""
    swift_files = find_swift_files(project_dir)

    all_views = {}
    all_navigations = []

    for fp in swift_files:
        views = extract_views(fp)
        for v in views:
            all_views[v['name']] = v
            navs = detect_navigation(fp, v['name'])
            all_navigations.extend(navs)

    raw_views = []
    screens = []
    for name, view in all_views.items():
        nav_info = next((n for n in all_navigations if n['target'] == name), None)
        if nav_info:
            view_type = nav_info['type']
            parent = nav_info['parent']
        else:
            view_type = 'root'
            parent = None

        confidence, reasons = score_view(name, view['file_path'], view_type, parent, view['has_preview'])
        screen = Screen(
            name=name,
            file_path=view['file_path'],
            view_type=view_type,
            navigation_parent=parent,
            has_preview=view['has_preview'],
            confidence=round(confidence, 2),
            reasons=reasons,
        )
        raw_views.append(screen)
        if include_all or confidence >= threshold:
            screens.append(screen)

    screens.sort(key=lambda s: (-s.confidence, s.file_path, s.name))
    raw_views.sort(key=lambda s: (-s.confidence, s.file_path, s.name))

    return {
        'project_dir': project_dir,
        'total_views': len(raw_views),
        'total_screens': len(screens),
        'screens': [asdict(s) for s in screens],
        'filtered_out': len(raw_views) - len(screens),
        'navigation_edges': all_navigations,
    }


def main():
    import argparse
    parser = argparse.ArgumentParser(description='Discover likely app screens from SwiftUI source.')
    parser.add_argument('project_directory')
    parser.add_argument('--include-all', action='store_true', help='Return every SwiftUI View, including components.')
    parser.add_argument('--threshold', type=float, default=0.55, help='Minimum confidence for likely screens.')
    args = parser.parse_args()

    project_dir = args.project_directory
    if not os.path.isdir(project_dir):
        print(f"Error: {project_dir} is not a directory")
        sys.exit(1)

    result = discover_screens(project_dir, include_all=args.include_all, threshold=args.threshold)
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
