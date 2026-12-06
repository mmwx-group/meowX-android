const fs = require('node:fs/promises');
const path = require('node:path');

async function releaseContext(github, context) {
  const repository = context.repo;
  const release_id = Number(process.env.RELEASE_DRAFT_ID);
  const tag = process.env.RELEASE_TAG;
  const { data: ref } = await github.rest.git.getRef({ ...repository, ref: `tags/${tag}` });
  const { data: annotatedTag } = await github.rest.git.getTag({ ...repository, tag_sha: ref.object.sha });
  if (annotatedTag.object.sha !== process.env.RELEASE_SOURCE_SHA) {
    throw new Error(`Release tag ${tag} points to an unexpected commit`);
  }
  const { data: draft } = await github.rest.repos.getRelease({ ...repository, release_id });
  if (!draft.draft || draft.tag_name !== tag) {
    throw new Error(`Release ${release_id} is not the expected draft`);
  }
  return { repository, release_id, version: tag.slice(1) };
}

async function upload({ github, context }) {
  const { repository, release_id, version } = await releaseContext(github, context);
  const prefix = `MeowX-Rust-${version}-`;
  const files = (await fs.readdir('dist')).filter((name) => name.startsWith(prefix));
  if (files.length === 0) throw new Error('No packages to stage');
  for (const name of files) {
    const data = await fs.readFile(path.join('dist', name));
    const { data: asset } = await github.rest.repos.uploadReleaseAsset({
      ...repository, release_id, name, data,
      headers: { 'content-type': 'application/octet-stream', 'content-length': data.length },
    });
    console.log(`${asset.name} ${asset.size} ${asset.digest}`);
  }
}

async function downloadLinuxAmd64({ github, context }) {
  const { repository, release_id, version } = await releaseContext(github, context);
  const { data: assets } = await github.rest.repos.listReleaseAssets({ ...repository, release_id });
  await fs.mkdir('dist', { recursive: true });
  for (const extension of ['deb', 'AppImage']) {
    const name = `MeowX-Rust-${version}-linux-amd64.${extension}`;
    const asset = assets.find((candidate) => candidate.name === name);
    if (!asset) throw new Error(`Missing asset ${name}`);
    const { data } = await github.rest.repos.getReleaseAsset({
      ...repository, asset_id: asset.id, headers: { accept: 'application/octet-stream' },
    });
    const contents = Buffer.from(data);
    if (contents.length !== asset.size) throw new Error(`Download size mismatch for ${name}`);
    await fs.writeFile(path.join('dist', name), contents);
  }
}

module.exports = { upload, downloadLinuxAmd64 };
