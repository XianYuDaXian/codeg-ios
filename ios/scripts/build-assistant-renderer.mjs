// Run from the WebUI checkout with pnpm dependencies installed. Xcode bundles the offline renderer.
import { createRequire } from 'node:module'
import { readFileSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'
const root = process.cwd()
const require = createRequire(resolve(root,'package.json'))
const source = readFileSync('src/app/globals.css','utf8')
const face = source.slice(source.indexOf('/* ── An assistant'), source.indexOf('/* A roster row dragged'))
if (!face.includes('@keyframes pa-face-z')) throw Error('Missing face animation rules')
const css = `@import "tailwindcss" source(none);
@source "./src/components/personal-agent/bot-avatar.tsx";
@source "./src/components/assistants/assistant-avatar.tsx";
@source "./src/components/ui/chart.tsx";
@source "./src/components/message/json-render-charts.tsx";
@theme inline {--color-foreground:var(--foreground);--color-background:var(--background);--color-muted-foreground:var(--muted-foreground);--color-border:var(--border)}
:root{${source.match(/  --motion-(?:bounce|breathe|ease-standard):[^;]+;/g).join('')}
--chart-1:#60a5fa;--chart-2:#14b8a6;--chart-3:#f59e0b;--chart-4:#a78bfa;--chart-5:#fb7185;
--foreground:#202124;--background:#fff;--muted-foreground:#666;--border:#ddd}
.dark{--foreground:#eee;--background:#19191c;--muted-foreground:#aaa;--border:#39393c;--chart-1:#93c5fd}
html,body,#root{width:100%;height:100%;margin:0;background:transparent;overflow:hidden;color:var(--foreground)}
#root{display:grid;place-items:center} [data-chart]{min-width:0;width:100%} .recharts-text{fill:var(--muted-foreground)}
${face}`
const styles = await require('postcss')([require('@tailwindcss/postcss')({base:root,optimize:true})]).process(css,{from:resolve('assistant.css')})
const entry = `import {createRoot} from 'react-dom/client';
import {BotAvatar} from '@/components/personal-agent/bot-avatar';
import Chart from '@/components/message/json-render-charts';
const root=createRoot(document.getElementById('root'));
window.renderAssistant=({dark,chart,avatar,look,star,size,name,dot})=>{
 document.documentElement.classList.toggle('dark',dark);
 root.render(chart?<Chart {...chart}/>:<span data-pa-face-host><BotAvatar {...{avatar,look,star,size,name,dot}}/></span>);
}`
const result=await require('esbuild').build({stdin:{contents:entry,loader:'tsx',resolveDir:root},jsx:'automatic',bundle:true,write:false,minify:true,target:'safari17',legalComments:'inline',define:{'process.env.NODE_ENV':'"production"'},alias:{'@':resolve('src')},plugins:[{name:'system-motion',setup(build){
 build.onResolve({filter:/^@\/hooks\/use-appearance$/},()=>({path:'motion',namespace:'ios'}));
 build.onLoad({filter:/.*/,namespace:'ios'},()=>({contents:'export const useChatAnimationsEnabled=()=>!matchMedia("(prefers-reduced-motion: reduce)").matches'}))
}}]})
writeFileSync(new URL('../App/AssistantRenderer.html',import.meta.url),`<!doctype html><meta charset=utf-8><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:"><style>${styles.css}</style><div id="root"></div><script>${result.outputFiles[0].text.replaceAll('</script','<\\/script')}</script>`)
