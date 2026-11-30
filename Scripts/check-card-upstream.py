"""Report changes to Card website sources used by the iOS client."""
from subprocess import PIPE, run
from tempfile import TemporaryDirectory


repository = "https://github.com/nbtca/card.git"
reviewed = "a00dfe52ff7cb50970c621cb4d4462d7d6a43ea3"
watched = (
    "src/cards/MemberCard.astro", "src/cards/pass.ts", "src/cards/passes/default.astro",
    "src/components/EventList.astro", "src/components/PassShelf.astro",
    "src/layouts/Base.astro", "src/lib/access.ts", "src/lib/attendee.ts", "src/middleware.ts",
    "src/pages/api/me/media.ts", "src/pages/e/[slug]/index.astro", "src/pages/e/index.astro",
    "src/pages/login.ts", "src/pages/me.astro", "src/pages/media/[...key].ts",
    "src/pages/members/[id].astro", "src/pages/members/index.astro",
)

with TemporaryDirectory(prefix="nbtca-card-source-") as folder:
    def git(*args):
        return run(["git", "--literal-pathspecs", "-C", folder, *args], check=True,
                   stdout=PIPE, text=True).stdout.strip()

    git("init", "--bare", "--quiet")
    git("fetch", "--quiet", "--no-tags", "--depth=1", "--filter=blob:none", repository,
        reviewed, "+refs/heads/main:refs/heads/main")
    current = git("rev-parse", "main")
    paths = git("ls-tree", "-r", "--name-only", reviewed, "--", *watched).splitlines()
    if set(paths) != set(watched):
        raise SystemExit("审阅版本缺少被监测的文件，请核对路径。")
    changes = git("diff", "--no-renames", "--name-status", reviewed, current, "--", *watched)
    if changes:
        print(changes)
        raise SystemExit(f"Card 模板已变更，请复核解析器和样例。{reviewed[:7]} → {current[:7]}")
    print(f"Card 所依赖的 {len(watched)} 个文件与审阅版本一致（main {current[:7]}）。")
