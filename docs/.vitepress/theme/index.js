import { h } from 'vue';
import Theme from 'vitepress/theme';
import '@fortawesome/fontawesome-free/css/fontawesome.css';
import '@fortawesome/fontawesome-free/css/solid.css';
import './styles/base.css';
import './styles/vars.css';
import 'floating-vue/dist/style.css';
import FloatingVue from 'floating-vue';
import FeaturePage from './components/FeaturePage.vue';
import InstallPage from './components/InstallPage.vue';
import AptStats from './components/AptStats.vue';
import GitHubStars from './components/GitHubStars.vue';

export default {
	...Theme,
	Layout() {
		return h(Theme.Layout, null, {
			'nav-bar-content-after': () => h(GitHubStars),
		});
	},
	enhanceApp({ app }) {
		app.use(FloatingVue);
		app.component('FeaturePage', FeaturePage);
		app.component('InstallPage', InstallPage);
		app.component('AptStats', AptStats);
	},
};
