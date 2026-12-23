<?php
/*
 * DNS record that the selected ACME CA checks to validate domains in advance.
 * Needs $v_acme_ca_choices, $user (owner of the domain) and an Alpine scope
 * with letsEncryptEnabled, acmeCa and acmeDefaultCa.
 */
foreach (acme_dcv_notices($v_acme_ca_choices, $user ?? "") as $dcv_ca_id => $dcv_notice) { ?>
	<div x-cloak x-show="letsEncryptEnabled && (acmeCa || acmeDefaultCa) === <?= tohtml(json_encode($dcv_ca_id)) ?>" class="alert alert-info u-mb10" role="alert">
		<i class="fas fa-exclamation"></i>
		<p><?= tohtml($dcv_notice) ?></p>
	</div>
<?php }
