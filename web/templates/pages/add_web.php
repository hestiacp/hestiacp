<!-- Begin toolbar -->
<div class="toolbar">
        <div class="toolbar-inner">
                <div class="toolbar-buttons">
                        <a class="button button-secondary button-back js-button-back" href="/list/web/">
                                <i class="fas fa-arrow-left icon-blue"></i><?= tohtml( _("Back")) ?>
                        </a>
                </div>
                <div class="toolbar-buttons">
                                <button type="submit" class="button" form="main-form">
                                        <i class="fas fa-floppy-disk icon-purple"></i><?= tohtml( _("Save")) ?>
                                </button>
                </div>
        </div>
</div>
<!-- End toolbar -->

<div class="container">

        <form id="main-form" name="v_add_web" method="post" class="js-enable-inputs-on-submit">
                <input type="hidden" name="token" value="<?= tohtml($_SESSION["token"]) ?>">
                <input type="hidden" name="ok" value="Add">

                <div class="form-container">
                        <h1 class="u-mb20"><?= tohtml( _("Add Web Domain")) ?></h1>
                        <?php show_alert_message($_SESSION); ?>
                                <div class="u-mb10">
                                        <label for="v_domain" class="form-label"><?= tohtml( _("Domain")) ?></label>
                                        <input type="text" class="form-control" name="v_domain" id="v_domain" value="<?= tohtml(trim($v_domain, "'")) ?>" required>
                                </div>
                                <?php if (!empty($ips_v4)) { ?>
                                <div class="<?= empty($ips_v6) ? "u-mb20" : "u-mb10" ?>">
                                        <label for="v_ip" class="form-label"><?= tohtml(empty($ips_v6) ? _("IP Address") : _("IPv4 Address")) ?></label>
                                        <select class="form-select" name="v_ip" id="v_ip">
                                                <?php
                                                        foreach ($ips_v4 as $ip => $value) {
                                                                $display_ip = htmlentities(empty($value['NAT']) ? $ip : "{$value['NAT']}");
                                                                $ip_selected = (!empty($v_ip) && $ip == $_POST['v_ip']) ? 'selected' : '';
                                                                echo "\t\t\t\t<option value=\"{$ip}\" {$ip_selected}>{$display_ip}</option>\n";
                                                        }
                                                ?>
                                        </select>
                                </div>
                                <?php } ?>
                                <?php if (!empty($ips_v6)) { ?>
                                <div class="u-mb20">
                                        <label for="v_ip6" class="form-label"><?= tohtml( _("IPv6 Address")) ?></label>
                                        <select class="form-select" name="v_ip6" id="v_ip6">
                                                <?php if (!empty($ips_v4)) { ?>
                                                <option value=""><?= tohtml( _("None")) ?></option>
                                                <?php } ?>
                                                <?php
                                                        foreach ($ips_v6 as $ip => $value) {
                                                                $ip_selected = ($ip == $v_ip6) ? 'selected' : '';
                                                                echo "\t\t\t\t<option value=\"" . htmlentities($ip) . "\" {$ip_selected}>" . htmlentities($ip) . "</option>\n";
                                                        }
                                                ?>
                                        </select>
                                </div>
                                <?php } ?>
                                <?php if (isset($_SESSION["DNS_SYSTEM"]) && !empty($_SESSION["DNS_SYSTEM"])) { ?>
                                        <?php if ($panel[$user_plain]["DNS_DOMAINS"] != "0") { ?>
                                                <div class="form-check u-mb10">
                                                        <input class="form-check-input" type="checkbox" name="v_dns" id="v_dns" <?php if (empty($v_dns) && $panel[$user_plain]["DNS_DOMAINS"] != "0"); ?>>
                                                        <label for="v_dns">
                                                                <?= tohtml( _("DNS Support")) ?>
                                                        </label>
                                                </div>
                                        <?php } ?>
                                <?php } ?>
                                <?php if (isset($_SESSION["IMAP_SYSTEM"]) && !empty($_SESSION["IMAP_SYSTEM"])) { ?>
                                        <?php if ($panel[$user_plain]["MAIL_DOMAINS"] != "0") { ?>
                                                <div class="form-check">
                                                        <input class="form-check-input" type="checkbox" name="v_mail" id="v_mail" <?php if (empty($v_mail) && $panel[$user_plain]["MAIL_DOMAINS"] != "0"); ?>>
                                                        <label for="v_mail">
                                                                <?= tohtml( _("Mail Support")) ?>
                                                        </label>
                                                </div>
                                        <?php } ?>
                                <?php } ?>
                </div>

        </form>

</div>
