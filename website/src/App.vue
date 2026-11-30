<script setup>
import { computed, onMounted, ref } from 'vue'

const repository = 'https://github.com/Alchemist-Aloha/PhotoSim'
// Fallback when the GitHub API is unreachable or rate-limited; asset names follow PhotoSim-<version>-<suffix>.
const version = ref('1.4.1')
const release = computed(() => `${repository}/releases/download/v${version.value}`)
const file = (suffix) => `${release.value}/PhotoSim-${version.value}-${suffix}`
onMounted(async () => {
  try {
    const response = await fetch('https://api.github.com/repos/Alchemist-Aloha/PhotoSim/releases/latest', { headers: { Accept: 'application/vnd.github+json' } })
    const tag = response.ok && (await response.json()).tag_name
    if (/^v\d+\.\d+\.\d+$/.test(tag)) version.value = tag.slice(1)
  } catch {
    // Keep the fallback version.
  }
})
const asset = (path) => `${import.meta.env.BASE_URL}${path}`
const videoId = 'Pr5gyFOHdGA'
const videoEmbedUrl = `https://www.youtube-nocookie.com/embed/${videoId}?autoplay=1&rel=0`
const videoPlaying = ref(false)
const activeStep = ref(0)
const steps = [
  {
    title: 'Pick your spot',
    description: 'Drop a camera on the map, aim it, and choose your sensor and lens.',
    screen: 'map',
    alt: 'PhotoSim on Linux: Yosemite map with a camera field-of-view wedge and Sun and Moon bearings.',
  },
  {
    title: 'Preview the view',
    description: 'Look through your lens over real terrain, and scrub through time to watch the sky and light shift.',
    screen: 'preview',
    alt: 'PhotoSim on Linux: a 3D Yosemite terrain preview with a 24 mm camera frame and optics controls.',
  },
  {
    title: 'Check the calendar',
    description: 'See which nights work best for the Milky Way, then save your plan or export a PNG.',
    screen: 'calendar',
    alt: 'PhotoSim on Linux: June 2026 night calendar with astronomical observing scores and source information.',
  },
]
</script>

<template>
  <a class="skip-link" href="#main">Skip to content</a>
  <header class="site-header page-width">
    <a class="brand" href="#" aria-label="PhotoSim home">
      <img :src="asset('icon.svg')" width="32" height="32" alt="" />
      PhotoSim
    </a>
    <nav aria-label="Main navigation">
      <a href="#demo">Video</a>
      <a href="#workflow">How it works</a>
      <a href="#android">Android</a>
      <a :href="repository">Source <span aria-hidden="true">↗</span></a>
    </nav>
  </header>

  <main id="main">
    <section class="intro page-width" aria-labelledby="intro-title">
      <h1 id="intro-title">Before you go,<br /><span class="intro-accent">see what your <span class="lens">lens</span> will see.</span></h1>
      <p class="intro-copy"><strong>A free, open-source photography planner for Linux and Android.</strong><br class="desktop-break" /> Check sightlines over real terrain and time the Sun, Moon, and Milky Way.</p>
    </section>

    <section id="demo" class="video-section page-width" aria-label="PhotoSim launch video">
      <div class="video-frame">
        <iframe
          v-if="videoPlaying"
          :src="videoEmbedUrl"
          title="PhotoSim launch video"
          allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share"
          referrerpolicy="strict-origin-when-cross-origin"
          allowfullscreen
        />
        <button
          v-else
          type="button"
          class="video-poster"
          aria-label="Play PhotoSim 30-second launch video"
          @click="videoPlaying = true"
        >
          <img
            :src="asset('video-cover.jpg')"
            alt="PhotoSim 30-second launch video cover showing Yosemite sunset, Milky Way, and map field-of-view"
            width="1280"
            height="720"
            fetchpriority="high"
          />
          <span class="video-play" aria-hidden="true">
            <svg viewBox="0 0 24 24" width="28" height="28" focusable="false">
              <path d="M8 5.14v13.72a1 1 0 0 0 1.52.85l11.02-6.86a1 1 0 0 0 0-1.7L9.52 4.29A1 1 0 0 0 8 5.14Z" fill="currentColor" />
            </svg>
          </span>
        </button>
      </div>
    </section>

    <section id="workflow" class="workflow-section page-width" aria-labelledby="workflow-title">
      <h2 id="workflow-title">Three workspaces, one shared camera.</h2>
      <div class="workflow-layout">
        <div class="workflow-controls">
          <ol class="steps" aria-label="Explore the photography workflow">
            <li v-for="(step, index) in steps" :key="step.screen">
              <button
                :aria-pressed="activeStep === index"
                aria-controls="workspace-preview"
                @click="activeStep = index"
              >
                <span class="step-number" aria-hidden="true">0{{ index + 1 }}</span>
                <span class="step-body">
                  <span class="step-title">{{ step.title }}</span>
                  <span class="step-reveal"><span><span class="step-description">{{ step.description }}</span></span></span>
                </span>
                <span class="step-arrow" aria-hidden="true"></span>
              </button>
            </li>
          </ol>
          <a class="button" href="#download">Get PhotoSim <span aria-hidden="true">↓</span></a>
        </div>
        <div id="workspace-preview" class="workspace-preview">
          <div class="desktop-screen">
            <img
              v-for="(step, index) in steps"
              :key="step.screen"
              :class="{ active: activeStep === index }"
              :src="asset(`screenshots/linux-${step.screen}.png`)"
              :alt="step.alt"
              width="1259"
              height="1021"
              loading="lazy"
            />
          </div>
        </div>
      </div>
    </section>

    <section id="android" class="android-section" aria-labelledby="android-title">
      <div class="page-width android-layout">
        <div class="android-copy">
          <h2 id="android-title">The same planner,<br />built for your phone.</h2>
          <p>Use the map, 3D terrain preview, and night calendar on Android with a touch-friendly layout.</p>
          <p>Drag to aim, pinch to zoom your focal length, and tuck the controls away when you just want to look at the frame.</p>
          <a class="text-link" href="#download">Get the Android APK <span aria-hidden="true">↓</span></a>
        </div>
        <div class="phone-gallery">
          <figure v-for="screen in ['map', 'preview', 'calendar']" :key="screen">
            <a :href="asset(`screenshots/android-${screen}.png`)" :aria-label="`View full-size Android ${screen} screenshot`">
              <img :src="asset(`screenshots/android-${screen}.png`)" :alt="`PhotoSim Android ${screen === 'preview' ? '3D terrain preview' : screen === 'calendar' ? 'night calendar' : 'Yosemite camera map'}`" width="1080" height="2400" loading="lazy" />
            </a>
          </figure>
        </div>
      </div>
    </section>

    <section class="field-notes page-width" aria-labelledby="notes-title">
      <h2 id="notes-title">A planning aid,<br />not a photograph.</h2>
      <div class="notes-copy">
        <p>Geometry is the part you can trust: camera placement, field of view, and Sun, Moon, and star positions are all calculated from your coordinates and time.</p>
        <p>Lighting, exposure, clouds, and night-sky brightness are visual approximations—and public terrain and imagery can miss small features or show old shadows. You’ll need an internet connection the first time you load a new area.</p>
        <a class="text-link" :href="`${repository}/blob/main/docs/night-calendar.md`">Read about data sources and limits <span aria-hidden="true">↗</span></a>
      </div>
    </section>

    <section id="download" class="download-section page-width" aria-labelledby="download-title">
      <div class="download-heading">
        <h2 id="download-title">Download PhotoSim</h2>
        <p>Choose your platform.<br />Latest release: <a :href="`${repository}/releases/tag/v${version}`">v{{ version }}</a></p>
      </div>
      <div class="downloads">
        <article>
          <h3>Linux</h3>
          <p>Desktop app for scouting locations and testing compositions on a larger screen.</p>
          <a class="button" :href="file('x86_64.AppImage')">Download AppImage <span aria-hidden="true">↓</span></a>
          <div class="package-links">
            <a :href="file('x86_64.deb')">Debian / Ubuntu (.deb)</a>
            <a :href="file('x86_64.pkg.tar.zst')">Arch (.pkg.tar.zst)</a>
          </div>
          <p class="small-note">x86_64 · glibc 2.39+ · GTK 3</p>
        </article>
        <article>
          <h3>Android</h3>
          <p>The same tools with touch controls for phones and tablets.</p>
          <a class="button" :href="file('arm64-v8a.apk')">Download APK · ARM64 <span aria-hidden="true">↓</span></a>
          <div class="package-links">
            <a :href="file('armeabi-v7a.apk')">ARMv7 APK</a>
            <a :href="file('x86_64.apk')">x86_64 APK</a>
          </div>
          <p class="small-note">Android 10+ · Sideloaded APK</p>
        </article>
      </div>
      <div class="release-links">
        <a :href="`${repository}/releases`">All releases & checksums</a>
        <a :href="`${repository}/blob/main/docs/releases.md`">Install & build notes</a>
      </div>
    </section>
  </main>

  <footer class="site-footer page-width">
    <a class="brand" href="#">PhotoSim</a>
    <p>Open-source landscape and night-sky planner.</p>
    <a :href="`${repository}/blob/main/LICENSE`">GPL-3.0-only</a>
    <a :href="repository">View on GitHub <span aria-hidden="true">↗</span></a>
  </footer>
</template>
